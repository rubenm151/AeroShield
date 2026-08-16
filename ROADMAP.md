# AeroShield — Roadmap a producto en testnet

## Contexto

Hoy AeroShield es un único contrato Foundry (`src/FlightInsurance.sol`, 203 líneas) desplegado en
Sepolia en `0x64df7dBeb154070dbb5177ce6dCCed1f96e84A33`, con 22 tests unitarios y CI. Funciona como
ejercicio, pero como producto le faltan tres cosas y ninguna es cosmética:

1. **El dinero entra y no sale.** No hay `withdraw`. Las primas de vuelos puntuales, los `fund()` y
   el ETH que llegue por `receive()` quedan bloqueados para siempre. Nadie pondría capital ahí.
2. **No hay control de solvencia.** `buyPolicy` vende sin comprobar que el pool cubre los 0.4 ETH
   nuevos, y nada limita cuántas pólizas se escriben sobre un mismo vuelo. Quien sepa que un vuelo
   va con retraso compra N pólizas y saca 0.4N.
3. **No existe nada fuera del contrato.** Ni bot reportero, ni frontend, ni ABI publicada. La única
   forma de usarlo es `cast send`.

El objetivo: contrato con economía cerrada → bot que reporta vuelos desde una API real → web React
en Vercel donde buscas un vuelo, compras la póliza y reclamas el pago si hay retraso.

Decisiones ya tomadas: **oráculo = bot Node + API de vuelos** (no Chainlink Functions),
**contrato primero**, **buscador de vuelos con API real**. Git lo gestiona el usuario.

---

## Fase 1 — Cerrar la economía del contrato

Todo en `src/FlightInsurance.sol`. Un solo redespliegue al final de la fase.

### 1.1 Contabilidad de pasivo (esto desbloquea 1.2 y 1.3)

Una sola variable de estado nueva —el pasivo pendiente, la suma de los payouts de las pólizas
activas aún no pagadas— resuelve solvencia y `withdraw` a la vez.

- `buyPolicy` revierte con un error nuevo tipo `PoolInsolvent` si el balance no cubre el pasivo
  actual más el payout de la póliza que se está vendiendo. **Ojo:** cuando se ejecuta el cuerpo de
  la función el `msg.value` ya está sumado al balance del contrato; hay que descontarlo para no
  contar la prima entrante como respaldo de su propia póliza. Si pasa el check, suma el payout al
  pasivo.
- `payOut` resta el payout del pasivo **antes** del `.call`, respetando el orden checks-effects-
  interactions que el contrato ya aplica bien hoy.

### 1.2 `withdraw` — recuperación de capital

Función `onlyOwner` que solo permite sacar **capital libre**: balance menos pasivo pendiente. Error
propio si se pide de más. Es la única pieza que hace el contrato viable como pool: sin ella el
capital entra y nunca vuelve.

### 1.3 Cap de exposición por vuelo

Un contador de pólizas por vuelo dentro del struct `Flight` (entra en el mismo slot que
`departureTime` y `flightState`, así que no cuesta gas extra) y un máximo configurable por el owner.
`buyPolicy` lo comprueba y revierte al superarlo.

### 1.4 Salida de emergencia por inactividad del reportero

Si el bot muere, hoy la prima queda atrapada para siempre y el `PolicyState.Expired` declarado no se
usa nunca. Mínimo viable: una función `refund` que el beneficiario puede llamar cuando el vuelo
sigue en `NotReported` pasado un plazo desde la salida (48h). Devuelve la prima y libera el pasivo
pendiente asociado.

### 1.5 Ownership y pausa

Sustituir el `onlyOwner` casero (un `require` sin mensaje, incoherente con los custom errors del
resto) por **OpenZeppelin `Ownable2Step` + `Pausable`** — `forge install
OpenZeppelin/openzeppelin-contracts`. Borra código en vez de añadirlo, y sin transferencia de
ownership una key perdida congela el pool para siempre. La pausa aplica **solo a `buyPolicy`**: si
se filtra la key del reportero cierras las ventas sin bloquear los pagos legítimos.

### 1.6 Limpieza y config

- Borrar `enum PolicyState`, `error InvalidPolicyState`, y el campo `Policy.premium` si sigue sin leerse.
- `payOut` toma `uint128` mientras el mapping y `nextPolicyId` son `uint256` — unificar a `uint256`.
- Renombrar `PAYOUT_MULTIPLIER` → `PAYOUT_AMOUNT`: es un valor absoluto, no un multiplicador.
- `foundry.toml`: activar el optimizador (hoy está apagado), añadir el `[profile.ci]` que el workflow
  ya invoca vía `FOUNDRY_PROFILE` pero que no existe, y un bloque `[etherscan]` para verificar.
- NatSpec en las funciones públicas — el frontend y quien lea el código lo van a agradecer.

### 1.7 Tests

Extender `test/FlightInsurance.t.sol` con: `withdraw` (caso feliz + intento de sacar capital
comprometido), venta con pool insuficiente, cap por vuelo, `refund` tras el plazo, pausa,
transferencia de ownership, y el TODO pendiente de la línea 22 —el branch `TransferFailed` con un
contrato malicioso que rechaza ETH—.

Añadir **un invariant test** en `test/invariant/`, que es justo lo que este contrato pide: el
balance del contrato nunca puede quedar por debajo del pasivo pendiente. Si eso se rompe, alguien
no cobra.

### 1.8 Redespliegue

En `script/FlightInsurance.s.sol`: financiar el pool en el propio deploy y añadir `--verify`. Anotar
la nueva dirección — la actual queda obsoleta y hay que actualizar la memoria del proyecto.

**Verificación fase 1:** `forge test -vvv` en verde, `forge coverage` por encima del actual, contrato
verificado en Etherscan Sepolia, y una compra + reporte + cobro manual con `cast` de punta a punta.

---

## Fase 2 — Bot reportero

Directorio nuevo `bot/`, TypeScript, unas 150 líneas. Node 20+, `viem` + `node-cron` + `dotenv`.

- Lee los eventos `PolicyBought` con `getLogs` para saber qué vuelos hay que vigilar, guardando el
  último bloque procesado en un JSON. Sin base de datos.
- Consulta la API de vuelos (**AeroDataBox** vía RapidAPI, o **AviationStack** free tier) por número
  de vuelo y fecha.
- Traduce el resultado a `FlightState`: retraso real ≥ 45 min o cancelación → `Delayed`/`Canceled`;
  en otro caso `OnTime`. **Esta es la decisión que el contrato no toma:** el umbral de 45 minutos
  vive aquí, no on-chain (el `MIN_DELAY_FOR_PAYOUT` del contrato es solo un cooldown de reclamación,
  no mide retraso).
- Llama a `reportFlightStatus` con la key del reportero. Idempotente: si el vuelo ya está reportado
  la tx revierte con `InvalidFlightState` y se ignora sin ruido.
- Cron cada 15 minutos, log a stdout.

Codificación del `flightId`: **fijarla ahora y documentarla**, porque contrato, bot y web tienen que
coincidir exactamente. Propuesta: hash del número de vuelo en mayúsculas más la fecha de salida UTC
en formato `YYYYMMDD`.

**Verificación fase 2:** comprar una póliza sobre un vuelo real que ya salió con retraso, dejar
correr el bot, y ver el `FlightReported` aparecer en Etherscan sin tocar nada.

---

## Fase 3 — Frontend React + TypeScript

Directorio `web/`. Vite + React + TS + **wagmi v2 + viem**. Conector `injected` (MetaMask) y punto —
sin RainbowKit hasta que de verdad haga falta soportar más de una wallet.

Cuatro pantallas, nada más:

1. **Buscar vuelo** — número y fecha, llamada al proxy de la API, muestra horario y estado real.
2. **Comprar póliza** — `buyPolicy` con el `flightId` derivado de la búsqueda. Refleja el cutoff de
   24h y el cap por vuelo **antes** de mandar la tx, para no quemar gas en un revert.
3. **Mis pólizas** — `getLogs` de `PolicyBought` filtrado por beneficiario, más lecturas en batch
   para el estado de cada una. Sin subgraph.
4. **Reclamar** — botón de `payOut` habilitado solo cuando el estado del vuelo y la ventana temporal
   lo permiten.

ABI: exportarla desde `out/` con un script npm (`forge inspect`) hacia `web/src/`. Nada de copiar y
pegar a mano, que se desincroniza al primer cambio.

**API key:** no puede acabar en el bundle. Una Vercel Edge Function corta (`web/api/flight.ts`) que
hace de proxy con la key en variable de entorno.

**Deploy:** Vercel. La app y el proxy salen del mismo repo, sin infra aparte.

**Verificación fase 3:** desde la web desplegada, con MetaMask en Sepolia: buscar → comprar →
esperar al bot → reclamar. Recorrido completo sin tocar la terminal.

---

## Fase 4 — Pulido (cuando lo anterior funcione, no antes)

README de verdad —hoy es la plantilla de `forge init` y todavía habla de `Counter.s.sol`— con el
modelo de confianza explícito, la dirección desplegada y el aviso de que la key del reportero es un
punto único de fallo. Slither o aderyn en CI, y `forge snapshot --check` para que `.gas-snapshot` no
se pudra en silencio. Panel de admin en la web para `fund` / `withdraw` / `pause`.

---

## Qué queda deliberadamente fuera

- **Chainlink Functions.** El bot cubre lo mismo hoy; se migra cuando el modelo de confianza importe.
- **Subgraph.** `getLogs` de viem aguanta de sobra este volumen.
- **Precio dinámico por riesgo, stablecoins, feed ETH/USD.** 0.1 → 0.4 ETH fijo hasta que haya
  usuarios reales.
- **Corregir un reporte equivocado.** El reporte sigue siendo write-once; el `refund` de 1.4 cubre el
  caso grave (bot caído), no el de un reporte erróneo. Se añade si llega a pasar.

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import "../src/FlightInsurance.sol";

contract DeployFlightInsurance is Script {
    function run() external returns (address deployedContract) {
        vm.startBroadcast();

        address flightReporter = vm.envAddress("FLIGHT_REPORTER_ADDRESS");

        FlightInsurance flightInsurance = new FlightInsurance(msg.sender, flightReporter);
        flightInsurance.fund{value:10 ether}();
        vm.stopBroadcast();

        console.log("FlightInsurance deployed to:", address(flightInsurance));

        return address(flightInsurance);
    }
}

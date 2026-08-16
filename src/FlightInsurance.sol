// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

enum PolicyState {
    Active,
    PaidOut,
    Expired
}

enum FlightState {
    NotReported,
    OnTime,
    Delayed,
    Canceled
}

struct Policy {
    uint128 premium;
    uint128 payout;
    address beneficiary;
    bytes32 flightId;
    bool isAlreadyPaidOut;
}

struct Flight {
    uint128 departureTime;
    FlightState flightState;
    uint128 maxPolicyCounter;
}

error InvalidAmount();
error PolicyNotFound();
error FlightNotFound();
error InvalidPolicyState();
error SalesClosed();
error Unauthorized();
error PayoutNotActiveYet();
error PayoutAlreadyPaid();
error InvalidAddress();
error InvalidFlightId();
error ExistingFlightDepartureMismatch();
error InvalidFlightState();
error NotValidPayout();
error TransferFailed();
error TooEarlyToReport();
error PoolInsolvent();
error AllPoliciesCoveredPerFlight();

contract FlightInsurance {
    address public owner;
    address public flightReporter;
    uint128 public nextPolicyId;
    uint256 public reservedPayouts;

    uint128 public constant MIN_DELAY_FOR_PAYOUT = 45 minutes;
    uint128 public constant CUT_OFF_WINDOW = 24 hours;
    uint128 public constant POLICY_PREMIUM = 0.1 ether;
    uint128 public constant POLICY_PAYOUT = POLICY_PREMIUM * 4;
    uint128 public constant MAX_POLICY_PER_FLIGHT = 70;

    mapping(uint256 => Policy) public policies;
    mapping(bytes32 => Flight) public flights;

    event PolicyBought(
        address indexed beneficiary,
        bytes32 flightId,
        uint256 indexed policyId
    );
    event FlightReported(
        bytes32 indexed flightId,
        FlightState indexed _flightState
    );
    event PolicyPaidOut(
        uint128 policyId,
        bytes32 indexed _flightId,
        address indexed beneficiary,
        uint256 payout
    );
    event PolicyWithdrawn(
        uint128 policyId,
        bytes32 indexed _flightId,
        address indexed beneficiary,
        uint256 payout
    );

    event PoolFunded(address indexed funder, uint256 amount);

    event FlightReporterChanged(
        address indexed oldReporter,
        address indexed newReporter
    );

    constructor(address _owner, address _flightReporter) payable {
        if (_owner == address(0)) {
            revert InvalidAddress();
        }

        if (_flightReporter == address(0)) {
            revert InvalidAddress();
        }

        owner = _owner;
        flightReporter = _flightReporter;
        nextPolicyId = 1;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    function fund() external payable {
        if (msg.value == 0) revert InvalidAmount();

        emit PoolFunded(msg.sender, msg.value);
    }

    receive() external payable {}

    function setFlightReporter(address _flightReporter) external onlyOwner {
        if (_flightReporter == address(0)) revert InvalidAddress();
        address oldReporter = flightReporter;
        flightReporter = _flightReporter;
        emit FlightReporterChanged(oldReporter, _flightReporter);
    }

    function buyPolicy(
        bytes32 _flightId,
        uint128 _departureTime
    ) external payable {
        uint256 policyId = nextPolicyId;

        if (msg.value != POLICY_PREMIUM) {
            revert InvalidAmount();
        }

        if (_flightId == bytes32(0)) {
            revert InvalidFlightId();
        }

        if (_departureTime < block.timestamp + CUT_OFF_WINDOW) {
            revert SalesClosed();
        }

        Flight storage flight = flights[_flightId];
        if (flight.departureTime == 0) {
            flight.departureTime = _departureTime;
        } else if (flight.departureTime != _departureTime) {
            revert ExistingFlightDepartureMismatch();
        }

        if (flight.maxPolicyCounter >= MAX_POLICY_PER_FLIGHT) {
            revert AllPoliciesCoveredPerFlight();
        }
        flight.maxPolicyCounter++;

        Policy storage policy = policies[policyId];
        policy.premium = POLICY_PREMIUM;
        policy.payout = POLICY_PAYOUT;
        policy.beneficiary = msg.sender;
        policy.flightId = _flightId;
        policy.isAlreadyPaidOut = false;

        nextPolicyId++;
        reservedPayouts += POLICY_PAYOUT;
        
        if (address(this).balance < reservedPayouts) revert PoolInsolvent();

        emit PolicyBought(policy.beneficiary, policy.flightId, policyId);
    }

    function payOut(uint128 policyId) external {
        if (policyId == 0) {
            revert PolicyNotFound();
        }

        Policy storage policyToPayOut = policies[policyId];

        if (policyToPayOut.beneficiary == address(0)) {
            revert PolicyNotFound();
        }

        if (policyToPayOut.beneficiary != msg.sender) {
            revert Unauthorized();
        }

        Flight storage flightToPayOut = flights[policyToPayOut.flightId];

        if (
            flightToPayOut.flightState != FlightState.Delayed &&
            flightToPayOut.flightState != FlightState.Canceled
        ) {
            revert NotValidPayout();
        }

        if (
            block.timestamp <
            flightToPayOut.departureTime + MIN_DELAY_FOR_PAYOUT
        ) {
            revert PayoutNotActiveYet();
        }

        if (policyToPayOut.isAlreadyPaidOut) {
            revert PayoutAlreadyPaid();
        }

        policyToPayOut.isAlreadyPaidOut = true;

        reservedPayouts -= policyToPayOut.payout;

        (bool ok, ) = msg.sender.call{value: policyToPayOut.payout}("");
        if (!ok) {
            revert TransferFailed();
        }

        emit PolicyPaidOut(
            policyId,
            policyToPayOut.flightId,
            msg.sender,
            policyToPayOut.payout
        );
    }

    function reportFlightStatus(
        bytes32 _flightId,
        FlightState _flightState
    ) external {
        if (msg.sender != owner && msg.sender != flightReporter) {
            revert Unauthorized();
        }

        if (_flightState == FlightState.NotReported) {
            revert InvalidFlightState();
        }

        if (_flightId == bytes32(0)) {
            revert InvalidFlightId();
        }

        Flight storage flightToReport = flights[_flightId];

        if (flightToReport.departureTime == 0) {
            revert FlightNotFound();
        }

        if (block.timestamp < flightToReport.departureTime) {
            revert TooEarlyToReport();
        }

        if (flightToReport.flightState != FlightState.NotReported) {
            revert InvalidFlightState();
        }

        flightToReport.flightState = _flightState;

        if (_flightState == FlightState.OnTime) {
            reservedPayouts -=
                uint256(flightToReport.maxPolicyCounter) *
                POLICY_PAYOUT;
        }

        emit FlightReported(_flightId, _flightState);
    }

    function sweep() external onlyOwner {
        uint256 surplus = address(this).balance - reservedPayouts;
        if (surplus == 0) revert InvalidAmount();

        (bool ok, ) = msg.sender.call{value: surplus}("");
        if (!ok) {
            revert TransferFailed();
        }
    }
}

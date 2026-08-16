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

contract FlightInsurance {
    address public owner;
    address public flightReporter;
    uint256 public nextPolicyId;

    uint128 public constant MIN_DELAY_FOR_PAYOUT = 45 minutes;
    uint128 public constant CUT_OFF_WINDOW = 24 hours;
    uint128 public constant POLICY_PREMIUM = 0.1 ether;
    uint128 public constant PAYOUT_MULTIPLIER = POLICY_PREMIUM * 4;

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
        require(msg.sender == owner);
        _;
    }

    receive() external payable {}

    function fund() external payable {
        if (msg.value == 0) revert InvalidAmount();

        emit PoolFunded(msg.sender, msg.value);
    }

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

        Policy storage policy = policies[policyId];
        policy.premium = POLICY_PREMIUM;
        policy.payout = PAYOUT_MULTIPLIER;
        policy.beneficiary = msg.sender;
        policy.flightId = _flightId;
        policy.isAlreadyPaidOut = false;

        nextPolicyId++;

        emit PolicyBought(policy.beneficiary, policy.flightId, policyId);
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

        emit FlightReported(_flightId, _flightState);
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

        if (policyToPayOut.isAlreadyPaidOut == true) {
            revert PayoutAlreadyPaid();
        }

        policyToPayOut.isAlreadyPaidOut = true;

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

    function withdraw(address user, uint128 policyId) external {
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

        if (policyToPayOut.isAlreadyPaidOut == true) {
            revert PayoutAlreadyPaid();
        }

        (bool ok, ) = user.call{value: policyToPayOut.payout}("");
        if (!ok) {
            revert TransferFailed();
        }
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "lib/forge-std/src/Test.sol";
import {
    FlightInsurance,
    InvalidAddress,
    InvalidAmount,
    InvalidFlightId,
    SalesClosed,
    ExistingFlightDepartureMismatch,
    FlightState,
    PolicyNotFound,
    Unauthorized,
    InvalidFlightState,
    TooEarlyToReport,
    NotValidPayout,
    PayoutNotActiveYet,
    PayoutAlreadyPaid,
    AllPoliciesCoveredPerFlight
} from "../src/FlightInsurance.sol";

//TODO ADD TRANSFER FAILED TEST WITH MALICIOUS CONTRACT

contract FlightInsuranceTest is Test {
    FlightInsurance private flightInsurance;
    address private owner = makeAddr("owner");
    address private flightReporter = makeAddr("flightReporter");
    address buyer = makeAddr("buyer");

    bytes32 private constant VALID_FLIGHT_ID = keccak256("IB3171-2026-05-15");
    uint128 private validDepartureTime;

    function setUp() public {
        flightInsurance = new FlightInsurance(owner, flightReporter);
        vm.deal(buyer, 1 ether);
        vm.deal(address(flightInsurance), 100 ether);

        validDepartureTime = uint128(block.timestamp + 72 hours);
    }

    //////Buy Policy Tests ///////

    function test_buyPolicy_storesStateCorrectly() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        (uint128 premium, uint128 payout, address beneficiary, bytes32 flightId, bool isAlreadyPaidOut) =
            flightInsurance.policies(1);

        assertEq(premium, 0.1 ether);
        assertEq(payout, 0.4 ether);
        assertEq(beneficiary, buyer);
        assertEq(flightId, VALID_FLIGHT_ID);
        assertFalse(isAlreadyPaidOut);

        (uint128 dt,,) = flightInsurance.flights(VALID_FLIGHT_ID);
        assertEq(dt, validDepartureTime);

        assertEq(address(flightInsurance).balance, 100.1 ether);
    }

    function test_AllPoliciesCoveredPerFlight() public {
        uint128 max = flightInsurance.MAX_POLICY_PER_FLIGHT();

        for (uint160 i = 1; i <= max; i++) {
            hoax(address(i), 0.1 ether); 
            flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);
        }

        vm.prank(buyer);
        vm.expectRevert(AllPoliciesCoveredPerFlight.selector);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);
    }

    function test_twoBuyersSameFlight() public {
        address buyer2 = makeAddr("buyer2");
        vm.deal(buyer2, 1 ether);

        vm.prank(buyer);

        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        (,, address beneficiary, bytes32 flightId,) = flightInsurance.policies(1);
        assertEq(beneficiary, buyer);
        assertEq(flightId, VALID_FLIGHT_ID);

        vm.prank(buyer2);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        (,, beneficiary, flightId,) = flightInsurance.policies(2);
        assertEq(beneficiary, buyer2);
        assertEq(flightId, VALID_FLIGHT_ID);

        (uint128 dt,,) = flightInsurance.flights(VALID_FLIGHT_ID);
        assertEq(dt, validDepartureTime);

        assertEq(address(flightInsurance).balance, 100.2 ether);
    }

    function test_fund() public {
        vm.expectRevert(InvalidAmount.selector);
        flightInsurance.fund{value: 0}();
    }

    function test_setInvalidFlightReporter() public {
        vm.prank(owner);
        vm.expectRevert(InvalidAddress.selector);
        flightInsurance.setFlightReporter(address(0));
    }

    function test_InvalidOwnerDeployment() public {
        vm.expectRevert(InvalidAddress.selector);
        new FlightInsurance(address(0), flightReporter);
    }

    function test_InvalidOracleDeployment() public {
        vm.expectRevert(InvalidAddress.selector);
        new FlightInsurance(owner, address(0));
    }

    function test_buyPolicyWrongAmount() public {
        vm.prank(buyer);
        vm.expectRevert(InvalidAmount.selector);
        flightInsurance.buyPolicy{value: 1 ether}(VALID_FLIGHT_ID, validDepartureTime);
    }

    function test_InvalidFlightId() public {
        vm.prank(buyer);
        vm.expectRevert(InvalidFlightId.selector);
        flightInsurance.buyPolicy{value: 0.1 ether}(bytes32(0), validDepartureTime);
    }

    function test_buyPolicy_revertsWhenInPast() public {
        vm.warp(1_000_000);
        uint128 pastTime = uint128(block.timestamp - 1);

        vm.prank(buyer);
        vm.expectRevert(SalesClosed.selector);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, pastTime);
    }

    function test_DepartureTimeMismatch() public {
        address buyer2 = makeAddr("buyer2");
        vm.deal(buyer2, 10 ether);
        uint128 mismatchingDepartureTime = uint128(block.timestamp + 96 hours);

        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.prank(buyer2);
        vm.expectRevert(ExistingFlightDepartureMismatch.selector);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, mismatchingDepartureTime);
    }

    function test_buyPolicy_emitsPolicyBought() public {
        uint256 expectedPolicyId = 1;

        vm.expectEmit(true, true, false, true, address(flightInsurance));
        emit FlightInsurance.PolicyBought(buyer, VALID_FLIGHT_ID, expectedPolicyId);

        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);
    }

    //////Report Flight Status Tests ///////

    function test_reportFlightStatusHappyPath() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.warp(block.timestamp + 73 hours);

        vm.expectEmit(true, true, false, true, address(flightInsurance));
        emit FlightInsurance.FlightReported(VALID_FLIGHT_ID, FlightState.OnTime);

        vm.prank(flightReporter);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.OnTime);

        (, FlightState flightState,) = flightInsurance.flights(VALID_FLIGHT_ID);

        assertEq(uint8(flightState), uint8(FlightState.OnTime));
    }

    function test_reportInvalidFlightId() public {
        vm.prank(flightReporter);

        vm.expectRevert(InvalidFlightId.selector);
        flightInsurance.reportFlightStatus(bytes32(0), FlightState.OnTime);
    }

    function test_reportByOwner() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.warp(block.timestamp + 73 hours);

        vm.expectEmit(true, true, false, true, address(flightInsurance));
        emit FlightInsurance.FlightReported(VALID_FLIGHT_ID, FlightState.OnTime);

        vm.prank(owner);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.OnTime);

        (, FlightState flightState,) = flightInsurance.flights(VALID_FLIGHT_ID);

        assertEq(uint8(flightState), uint8(FlightState.OnTime));
    }

    function test_InvalidFlightStateDoubleReporting() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.warp(block.timestamp + 73 hours);

        vm.prank(flightReporter);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.OnTime);

        vm.prank(flightReporter);
        vm.expectRevert(InvalidFlightState.selector);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.OnTime);
    }

    function test_unauthorizedFlightReport() public {
        vm.prank(buyer);

        vm.expectRevert(Unauthorized.selector);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.OnTime);
    }

    function test_IncorrectFlightStateToReport() public {
        vm.prank(flightReporter);

        vm.expectRevert(InvalidFlightState.selector);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.NotReported);
    }

    function test_reportTooEarlyFlight() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.warp(block.timestamp + 70 hours);

        vm.prank(flightReporter);

        vm.expectRevert(TooEarlyToReport.selector);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.OnTime);
    }

    //////PayOut Tests ///////

    function test_PayOutHappyPath() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);
        uint256 buyerBalanceBefore = buyer.balance;

        vm.warp(block.timestamp + 73 hours);

        vm.prank(flightReporter);

        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.Delayed);

        (, uint128 payout, address beneficiary,, bool isAlreadyPaidOut) = flightInsurance.policies(1);

        vm.prank(buyer);
        vm.expectEmit(true, true, false, true);
        emit FlightInsurance.PolicyPaidOut(1, VALID_FLIGHT_ID, beneficiary, payout);

        assertFalse(isAlreadyPaidOut);
        flightInsurance.payOut(1);
        assertEq(buyer.balance, buyerBalanceBefore + 0.4 ether);
    }

    function test_InvalidPolicyId() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.expectRevert(PolicyNotFound.selector);
        flightInsurance.payOut(0);
    }

    function test_Unauthorized() public {
        address buyer2 = makeAddr("buyer2");

        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.prank(buyer2);
        vm.expectRevert(Unauthorized.selector);
        flightInsurance.payOut(1);
    }

    function test_invalidFlightState() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.warp(block.timestamp + 76 hours);
        vm.prank(flightReporter);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.OnTime);

        vm.prank(buyer);
        vm.expectRevert(NotValidPayout.selector);
        flightInsurance.payOut(1);
    }

    function test_PayOutNotActive() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.warp(block.timestamp + 72 hours);
        vm.prank(flightReporter);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.Canceled);

        vm.prank(buyer);
        vm.expectRevert(PayoutNotActiveYet.selector);
        flightInsurance.payOut(1);
    }

    function test_policyIsAlreadyPaidOut() public {
        vm.prank(buyer);
        flightInsurance.buyPolicy{value: 0.1 ether}(VALID_FLIGHT_ID, validDepartureTime);

        vm.warp(block.timestamp + 73 hours);
        vm.prank(flightReporter);
        flightInsurance.reportFlightStatus(VALID_FLIGHT_ID, FlightState.Canceled);

        vm.prank(buyer);
        flightInsurance.payOut(1);

        vm.prank(buyer);
        vm.expectRevert(PayoutAlreadyPaid.selector);
        flightInsurance.payOut(1);
    }

    function test_sweepNotOwner() public {
        vm.prank(buyer);
        vm.expectRevert(Unauthorized.selector);
        flightInsurance.sweep();
    }
}

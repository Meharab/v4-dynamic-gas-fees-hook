// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;
 
import {BaseHook} from "v4-hooks-public/src/base/BaseHook.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/types/BeforeSwapDelta.sol";
import {SwapParams} from "v4-core/types/PoolOperation.sol";
 
/**
 * @notice To make this a production-level system, you probably want to do some simple financial modelling to make sure that users aren't intentionally setting a higher gas price
 */
contract GasPriceFeesHook is BaseHook {
    using LPFeeLibrary for uint24;

    // event UpdatedFee(uint24); // for debugging purposes to see fee changes in the test logs (-vvvvv)
 
    // Keeping track of the moving average gas price
    uint128 public movingAverageGasPrice;
    // How many times has the moving average been updated?
    // Needed as the denominator to update it the next time based on the moving average formula
    uint104 public movingAverageGasPriceCount;
 
    // The default base fees we will charge
    uint24 public constant BASE_FEE = 5000; // 0.5%
    // 0.1234% = 1234, 1% = 10000, 0.0001% = 1
 
    error MustUseDynamicFee();
 
    // Initialize BaseHook parent contract in the constructor
    constructor(IPoolManager _poolManager) BaseHook(_poolManager) {
		updateMovingAverage();
    }

    /**
     * @notice technically to have the most accurate tracking possible - we should enable every single hook function and if nothing else at least use them to update our moving average.
     */
    // Update our moving average gas price
    function updateMovingAverage() internal {
        // capture the gas price of the transaction
        uint128 gasPrice = uint128(tx.gasprice);
    
        // we need to find the new average gas price
        // New Average = ((Old Average * # of Txns Tracked) + Current Gas Price) / (# of Txns Tracked + 1)
        movingAverageGasPrice =
            ((movingAverageGasPrice * movingAverageGasPriceCount) + gasPrice) / (movingAverageGasPriceCount + 1);
    
        // increment the gas price count for the future calculation
        movingAverageGasPriceCount++;
    }
 
    // Required override function for BaseHook to let the PoolManager know which hooks are implemented
    function getHookPermissions()
        public
        pure
        override
        returns (Hooks.Permissions memory)
    {
        return
            Hooks.Permissions({
                beforeInitialize: true,
                afterInitialize: false,
                beforeAddLiquidity: false,
                beforeRemoveLiquidity: false,
                afterAddLiquidity: false,
                afterRemoveLiquidity: false,
                beforeSwap: true,
                afterSwap: true,
                beforeDonate: false,
                afterDonate: false,
                beforeSwapReturnDelta: false,
                afterSwapReturnDelta: false,
                afterAddLiquidityReturnDelta: false,
                afterRemoveLiquidityReturnDelta: false
            });
    }
 
    function _beforeInitialize(
        address,
        PoolKey calldata key,
        uint160
    ) internal pure override returns (bytes4) {
        // if key.fee is not using the dynamic fee flag, then it will revert
        // `.isDynamicFee()` function comes from using the `LPFeeLibrary` for `uint24`
        if (!key.fee.isDynamicFee()) revert MustUseDynamicFee();
        return this.beforeInitialize.selector;
    }
 
    // before a swap can happen we need to:
    // - get the current gas price
    // - compare our current gas price with our moving average
    // - calculate the amount of fee that should be charged on the pool
    // - update the swap fees in the pool manager
    /**
     * @notice The third bullet point - figuring out how much fees to be charged - is something we can get fancy about. You can have all sorts of polynomial curves to figure this out.
     */
    function _beforeSwap(
        address,
        PoolKey calldata key,
        SwapParams calldata,
        bytes calldata
    ) internal view override returns (bytes4, BeforeSwapDelta, uint24) {
        // get the fee from the current gas price
        uint24 fee = getFee();
        // emit UpdatedFee(fee);
        // If we wanted to generally update LP fee for a longer-term than per-swap
        // poolManager.updateDynamicLPFee(key, fee);
        // assign the fee with the OVERRIDE_FEE_FLAG
        uint24 feeWithFlag = fee | LPFeeLibrary.OVERRIDE_FEE_FLAG;
        return (
            this.beforeSwap.selector,
            BeforeSwapDeltaLibrary.ZERO_DELTA,
            feeWithFlag
        );
    }

    // calculate the fees based on tx gas price
    function getFee() internal view returns (uint24) {
        uint128 gasPrice = uint128(tx.gasprice);
    
        // if gasPrice > movingAverageGasPrice * 1.1 (+10%), then half the fees
        if (gasPrice > (movingAverageGasPrice * 11) / 10) {
            return BASE_FEE / 2;
        }
    
        // if gasPrice < movingAverageGasPrice * 0.9 (-10%), then double the fees
        if (gasPrice < (movingAverageGasPrice * 9) / 10) {
            return BASE_FEE * 2;
        }
    
        // if within +/- 10%, then return the base fee
        return BASE_FEE;
    }
 
    function _afterSwap(
        address,
        PoolKey calldata,
        SwapParams calldata,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, int128) {
		updateMovingAverage();
        return (this.afterSwap.selector, 0);
    }
}
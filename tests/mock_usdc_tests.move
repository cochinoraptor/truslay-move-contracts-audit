#[test_only]
module agent_firewall::mock_usdc_tests {
    use sui::coin::{Self, CoinMetadata, TreasuryCap};
    use sui::test_scenario;
    use agent_firewall::mock_usdc::{Self, MOCK_USDC};

    const PUBLISHER: address = @0xC0FFEE;

    /// REGRESSION TRSLSCA-10: publishing freezes `CoinMetadata` and `TreasuryCap`,
    /// so no owner holds them and no key can mint more of the mock. The supply
    /// starts at zero and no mint path is reachable.
    #[test]
    fun init_freezes_metadata_and_treasury() {
        let mut scenario = test_scenario::begin(PUBLISHER);
        {
            mock_usdc::publish_for_testing(scenario.ctx());
        };
        scenario.next_tx(PUBLISHER);
        // The handles are frozen (immutable inventory), not transferred to the sender.
        assert!(test_scenario::has_most_recent_immutable<TreasuryCap<MOCK_USDC>>(), 700);
        assert!(test_scenario::has_most_recent_immutable<CoinMetadata<MOCK_USDC>>(), 701);
        assert!(
            !test_scenario::has_most_recent_for_sender<TreasuryCap<MOCK_USDC>>(&scenario),
            702,
        );
        assert!(
            !test_scenario::has_most_recent_for_sender<CoinMetadata<MOCK_USDC>>(&scenario),
            703,
        );
        {
            let cap: TreasuryCap<MOCK_USDC> = test_scenario::take_immutable(&scenario);
            assert!(coin::total_supply(&cap) == 0, 704);
            test_scenario::return_immutable(cap);
        };
        {
            let meta: CoinMetadata<MOCK_USDC> = test_scenario::take_immutable(&scenario);
            assert!(coin::get_decimals(&meta) == 6, 705);
            test_scenario::return_immutable(meta);
        };
        scenario.end();
    }
}

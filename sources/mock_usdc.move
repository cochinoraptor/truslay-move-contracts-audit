/// mock_usdc.move — ACTIVO DE PRUEBA (solo Testnet) que hace el papel de USDC.
///
/// DECISIONS.md D10: el USDC nativo de Circle no es obtenible programáticamente
/// en Testnet sin cuentas externas, así que el MVP usa `MockUSDC` (6 decimales,
/// misma semántica de `Coin<T>`). Es explícitamente un stand-in: NADA de esto
/// toca dinero real. Producción: sustituir el tipo por
/// `0x...::usdc::USDC` (Circle) — el resto del código es genérico en T.
module agent_firewall::mock_usdc {
    use std::option;
    use sui::coin::{Self, Coin, TreasuryCap};

    /// Unidades menores: 6 decimales, como el USDC real.
    const DECIMALS: u8 = 6;

    public struct MOCK_USDC has drop {}

    /// TRSLSCA-10: el `CoinMetadata` y el `TreasuryCap` se congelan en vez de
    /// transferirse. Nadie puede cambiar la metadata ni acuñar más `MOCK_USDC`
    /// después de `init`, así que una clave no puede inflar el suministro del
    /// mock. Si un entorno de demo necesita acuñar, debe crear su propia moneda
    /// de prueba y no reutilizar este módulo.
    fun init(witness: MOCK_USDC, ctx: &mut TxContext) {
        publish(witness, ctx);
    }

    /// Creates the currency and freezes both handles (TRSLSCA-10). `init` and
    /// the test path share this code so the test covers the real behaviour.
    fun publish(witness: MOCK_USDC, ctx: &mut TxContext) {
        let (treasury, metadata) = coin::create_currency(
            witness, DECIMALS, b"mUSDC", b"Mock USDC (Testnet demo)",
            b"Stand-in del USDC real para el MVP del firewall. Solo Testnet.",
            option::none(), ctx,
        );
        transfer::public_freeze_object(metadata);
        transfer::public_freeze_object(treasury);
    }

    /// The test runner never executes `init` (DECISIONS.md D9), so the test calls
    /// the same publish path with the module's own witness.
    #[test_only]
    public fun publish_for_testing(ctx: &mut TxContext) {
        publish(MOCK_USDC {}, ctx);
    }

    /// Acuña mock-USDC. Solo el dueño del TreasuryCap (admin). El `Coin`
    /// resultante lo transfiere el llamador en la misma PTB (coin::mint del
    /// framework NO toma destinatario; quien llama hace transferObjects).
    public fun mint(
        cap: &mut TreasuryCap<MOCK_USDC>,
        amount: u64,
        ctx: &mut TxContext,
    ): Coin<MOCK_USDC> {
        coin::mint(cap, amount, ctx)
    }
}

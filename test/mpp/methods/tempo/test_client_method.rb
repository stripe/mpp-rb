# typed: ignore
# frozen_string_literal: true

require "test_helper"

class TestTempoExpectedRecipients < Minitest::Test
  ALLOWED = "0x0000000000000000000000000000000000000001" # same as examples/
  OTHER = "0xabcd"
  CURRENCY = "0x20c0000000000000000000000000000000000000"

  def make_method(expected_recipients:)
    Mpp::Methods::Tempo::TempoMethod.new(
      account: stub_account,
      expected_recipients: expected_recipients
    )
  end

  def make_challenge(recipient:, splits: nil)
    request = {
      "amount" => "1000000",
      "currency" => "USD",
      "recipient" => recipient
    }
    request["methodDetails"] = {"splits" => splits} if splits

    Mpp::Challenge.new(
      id: "test-id",
      method: "tempo",
      intent: "charge",
      request: request,
      realm: "test.example.com"
    )
  end

  def stub_account
    Struct.new(:address, :type) do
      def sign_hash(_digest)
        "\x33" * 64 + "\x1b"
      end
    end.new("0x0000000000000000000000000000000000000001", "local")
  end

  def test_rejects_unexpected_recipient
    method = make_method(expected_recipients: [ALLOWED])
    challenge = make_challenge(recipient: OTHER)

    err = assert_raises(ArgumentError) do
      method.create_credential(challenge)
    end
    assert_equal "Unexpected recipient: #{OTHER}", err.message
  end

  def test_allows_expected_recipient
    method = make_method(expected_recipients: [ALLOWED])
    challenge = make_challenge(recipient: ALLOWED)

    # Should pass recipient validation — no ArgumentError about unexpected recipient
    err = assert_raises(Exception) { method.create_credential(challenge) }
    refute_match(/Unexpected recipient/, err.message)
  end

  def test_expected_recipients_case_insensitive
    method = make_method(expected_recipients: [ALLOWED.downcase])
    challenge = make_challenge(recipient: "0x#{ALLOWED.delete_prefix("0x").upcase}")

    err = assert_raises(Exception) { method.create_credential(challenge) }
    refute_match(/Unexpected recipient/, err.message)
  end

  def test_rejects_unexpected_split_recipient
    method = make_method(expected_recipients: [ALLOWED])
    challenge = make_challenge(
      recipient: ALLOWED,
      splits: [{"recipient" => OTHER, "amount" => "500000"}]
    )

    err = assert_raises(ArgumentError) do
      method.create_credential(challenge)
    end
    assert_equal "Unexpected split recipient: #{OTHER}", err.message
  end

  def test_allows_expected_split_recipients
    method = make_method(expected_recipients: [ALLOWED, OTHER])
    challenge = make_challenge(
      recipient: ALLOWED,
      splits: [{"recipient" => OTHER, "amount" => "500000"}]
    )

    err = assert_raises(Exception) { method.create_credential(challenge) }
    refute_match(/Unexpected.*recipient/, err.message)
  end

  def test_skips_validation_when_no_allowlist
    method = Mpp::Methods::Tempo::TempoMethod.new(account: stub_account)
    challenge = make_challenge(recipient: OTHER)

    err = assert_raises(Exception) { method.create_credential(challenge) }
    refute_match(/Unexpected recipient/, err.message)
  end

  def test_awaiting_fee_payer_caps_gas_price_to_policy
    skip "eth/rlp gems not available" unless eth_and_rlp_available?

    method = Mpp::Methods::Tempo::TempoMethod.new(account: stub_account)
    Mpp::Methods::Tempo::Rpc.stub(:get_tx_params, [42_431, 0, 60_000_000_000]) do
      Mpp::Methods::Tempo::Rpc.stub(:estimate_gas, 21_000) do
        raw_tx, = method.send(
          :build_tempo_transfer,
          amount: 1_000_000,
          currency: CURRENCY,
          recipient: ALLOWED,
          memo: "0x#{"11" * 32}",
          rpc_url: "http://localhost:8545",
          expected_chain_id: 42_431,
          awaiting_fee_payer: true
        )

        decoded = decode_raw_tx(raw_tx, 0x78)

        assert_equal 50_000_000_000, int_value(decoded[1])
        assert_equal 60_000_000_000, int_value(decoded[2])
      end
    end
  end

  def eth_and_rlp_available?
    require "eth"
    require "rlp"
    true
  rescue LoadError
    false
  end

  def decode_raw_tx(raw_tx, prefix)
    require "rlp"

    bytes = [raw_tx.delete_prefix("0x")].pack("H*")
    assert_equal prefix, bytes.getbyte(0)
    RLP.decode(bytes[1..])
  end

  def int_value(value)
    return value if value.is_a?(Integer)
    return 0 if value.nil? || value == ""

    value.unpack1("H*").to_i(16)
  end
end

class TestTempoTransferEncoding < Minitest::Test
  RECIPIENT = TestTempoExpectedRecipients::ALLOWED
  CURRENCY = Mpp::Methods::Tempo::Defaults::PATH_USD
  MEMO = "0x#{"ab" * 32}"

  def setup
    @account = Struct.new(:address, :type) do
      def sign_hash(_digest)
        "\x33" * 64 + "\x1b"
      end
    end.new(RECIPIENT, "local")
    @method = Mpp::Methods::Tempo::TempoMethod.new(account: @account)
  end

  def test_rejects_abi_word_injection_before_rpc_or_signing
    attacker = "a" * 40
    injected_recipient = "0x#{attacker.rjust(64, "0")}#{(10**12).to_s(16).rjust(64, "0")}"
    challenge = make_challenge(recipient: injected_recipient, amount: "1")

    Mpp::Methods::Tempo::Rpc.stub(:get_tx_params, ->(*) { flunk "RPC must not be called" }) do
      error = assert_raises(ArgumentError) { @method.create_credential(challenge) }
      assert_equal "recipient must be a 20-byte hex address", error.message
    end
  end

  def test_both_encoders_reject_malformed_recipient
    [nil, "0xabcd", "0x#{"a" * 41}", "0x#{"g" * 40}", "0X#{"a" * 40}"].each do |recipient|
      assert_raises(ArgumentError) { @method.send(:encode_transfer, recipient, 1) }
      assert_raises(ArgumentError) { @method.send(:encode_transfer_with_memo, recipient, 1, MEMO) }
    end
  end

  def test_both_encoders_reject_non_uint256_amounts
    [-1, 1 << 256].each do |amount|
      assert_raises(ArgumentError) { @method.send(:encode_transfer, RECIPIENT, amount) }
      assert_raises(ArgumentError) { @method.send(:encode_transfer_with_memo, RECIPIENT, amount, MEMO) }
    end
  end

  def test_memo_must_be_exactly_32_hex_bytes
    ["0x#{"ab" * 31}", "0x#{"ab" * 33}", "0x#{"zz" * 32}", nil].each do |memo|
      assert_raises(ArgumentError) { @method.send(:encode_transfer_with_memo, RECIPIENT, 1, memo) }
    end
  end

  def test_rejects_malformed_currency_before_rpc_or_signing
    challenge = make_challenge(recipient: RECIPIENT, amount: "1", currency: "0xabc")

    Mpp::Methods::Tempo::Rpc.stub(:get_tx_params, ->(*) { flunk "RPC must not be called" }) do
      error = assert_raises(ArgumentError) { @method.create_credential(challenge) }
      assert_equal "currency must be a 20-byte hex address", error.message
    end
  end

  def test_calldata_submitted_for_signing_matches_challenge
    challenge = make_challenge(recipient: RECIPIENT, amount: "1234567")
    submitted_data = nil
    sign = lambda do |**kwargs|
      submitted_data = kwargs.fetch(:transfer_data)
      ["0xsigned", 4217]
    end

    credential = Mpp::Methods::Tempo::Rpc.stub(:get_tx_params, [4217, 0, 1]) do
      Mpp::Methods::Tempo::Rpc.stub(:estimate_gas, 21_000) do
        Mpp::Methods::Tempo::Transaction.stub(:build_signed_transfer, sign) do
          @method.create_credential(challenge)
        end
      end
    end

    assert_equal "0xsigned", credential.payload.fetch("signature")
    assert_equal 202, submitted_data.length
    assert_equal "95777d59", submitted_data[2, 8]
    assert_equal RECIPIENT.downcase.delete_prefix("0x"), submitted_data[10, 64][-40, 40]
    assert_equal Integer(challenge.request.fetch("amount")), submitted_data[74, 64].to_i(16)
  end

  def test_signed_credential_matches_challenge_recipient_and_amount
    skip "eth/rlp gems not available" unless eth_and_rlp_available?

    account = Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}")
    method = Mpp::Methods::Tempo::TempoMethod.new(account: account)
    challenge = make_challenge(recipient: RECIPIENT, amount: "1234567")

    credential = Mpp::Methods::Tempo::Rpc.stub(:get_tx_params, [4217, 0, 1]) do
      Mpp::Methods::Tempo::Rpc.stub(:estimate_gas, 21_000) do
        method.create_credential(challenge)
      end
    end

    raw_tx = credential.payload.fetch("signature")
    decoded = RLP.decode([raw_tx.delete_prefix("0x")].pack("H*")[1..])
    call = decoded[4].fetch(0)
    calldata = call[2].unpack1("H*")

    assert_equal CURRENCY.delete_prefix("0x"), call[0].unpack1("H*")
    assert_equal 200, calldata.length
    assert_equal "95777d59", calldata[0, 8]
    assert_equal RECIPIENT.downcase.delete_prefix("0x"), calldata[8, 64][-40, 40]
    assert_equal Integer(challenge.request.fetch("amount")), calldata[72, 64].to_i(16)
    assert_equal 65, decoded[13].bytesize
  end

  private

  def eth_and_rlp_available?
    require "eth"
    require "rlp"
    true
  rescue LoadError
    false
  end

  def make_challenge(recipient:, amount:, currency: CURRENCY)
    Mpp::Challenge.new(
      id: "challenge-123",
      method: "tempo",
      intent: "charge",
      request: {"amount" => amount, "currency" => currency, "recipient" => recipient},
      realm: "test.example.com"
    )
  end
end

class TestTempoMethodPaymentSuccessHook < Minitest::Test
  def test_factory_exposes_payment_success_hook
    hook = ->(_payload) {}
    intent = Struct.new(:name).new("charge")

    method = Mpp::Methods::Tempo.tempo(
      intents: {"charge" => intent},
      on_payment_success: hook
    )

    assert_same hook, method.on_payment_success
  end

  def test_rejects_non_callable_payment_success_hook
    [false, "not callable"].each do |hook|
      error = assert_raises(ArgumentError) do
        Mpp::Methods::Tempo::TempoMethod.new(on_payment_success: hook)
      end

      assert_equal "on_payment_success must be callable", error.message
    end
  end
end

class TestTempoChainPinning < Minitest::Test
  RECIPIENT = "0x0000000000000000000000000000000000000001"
  SIGNED_TX = "0xdeadbeef"

  def stub_account
    Struct.new(:address, :type).new(RECIPIENT, "local")
  end

  def make_method(chain_id:)
    Mpp::Methods::Tempo::TempoMethod.new(account: stub_account, chain_id: chain_id)
  end

  def make_challenge(chain_id: nil)
    request = {
      "amount" => "1000000",
      "currency" => "USD",
      "recipient" => RECIPIENT
    }
    request["methodDetails"] = {"chainId" => chain_id} if chain_id

    Mpp::Challenge.new(
      id: "test-id",
      method: "tempo",
      intent: "charge",
      request: request,
      realm: "test.example.com"
    )
  end

  # The pin check runs before `build_tempo_transfer`, so stubbing it keeps the
  # positive cases deterministic and network-free while still exercising the pin.
  # `source_chain_id` is the chain the transfer reports (used in the DID);
  # `expected_chain_id` is the resolved pin asserted as passed downstream.
  def with_stubbed_transfer(method, source_chain_id:, expected_chain_id:)
    stub = lambda do |*, **kwargs|
      assert_equal expected_chain_id, kwargs[:expected_chain_id]
      [SIGNED_TX, source_chain_id]
    end
    method.stub(:build_tempo_transfer, stub) { yield }
  end

  def test_rejects_conflicting_chain_id
    method = make_method(chain_id: 42_431)
    challenge = make_challenge(chain_id: 1)

    err = assert_raises(Mpp::Methods::Tempo::TransactionError) do
      method.create_credential(challenge)
    end
    assert_equal "Chain ID mismatch: expected 42431, got 1", err.message
  end

  def test_accepts_matching_chain_id
    method = make_method(chain_id: 42_431)
    challenge = make_challenge(chain_id: 42_431)

    credential = with_stubbed_transfer(method, source_chain_id: 42_431, expected_chain_id: 42_431) do
      method.create_credential(challenge)
    end

    assert_equal "did:pkh:eip155:42431:#{RECIPIENT}", credential.source
  end

  def test_accepts_matching_string_pinned_chain_id
    # chain_id may be configured as a String (e.g. from ENV); it should be
    # normalized before comparison so a matching chain is not rejected.
    method = make_method(chain_id: "42431")
    challenge = make_challenge(chain_id: 42_431)

    credential = with_stubbed_transfer(method, source_chain_id: 42_431, expected_chain_id: 42_431) do
      method.create_credential(challenge)
    end

    assert_equal "did:pkh:eip155:42431:#{RECIPIENT}", credential.source
  end

  def test_unpinned_accepts_any_chain_id
    method = make_method(chain_id: nil)
    challenge = make_challenge(chain_id: 1)

    # chain 1 is unknown to CHAIN_RPC_URLS and no pin is set, so no expected
    # chain is enforced downstream; the transfer's reported chain drives the DID.
    credential = with_stubbed_transfer(method, source_chain_id: 1, expected_chain_id: nil) do
      method.create_credential(challenge)
    end

    assert_equal "did:pkh:eip155:1:#{RECIPIENT}", credential.source
  end

  def test_omitted_challenge_chain_id_uses_pin
    method = make_method(chain_id: 42_431)
    challenge = make_challenge(chain_id: nil)

    credential = with_stubbed_transfer(method, source_chain_id: 42_431, expected_chain_id: 42_431) do
      method.create_credential(challenge)
    end

    assert_equal "did:pkh:eip155:42431:#{RECIPIENT}", credential.source
  end

  def test_custom_chain_string_pin_normalizes_downstream
    # Custom chain (not in CHAIN_RPC_URLS) with a String pin: the normalized
    # integer must reach the downstream check so a matching chain is not rejected.
    method = make_method(chain_id: "99999")
    challenge = make_challenge(chain_id: 99_999)

    credential = with_stubbed_transfer(method, source_chain_id: 99_999, expected_chain_id: 99_999) do
      method.create_credential(challenge)
    end

    assert_equal "did:pkh:eip155:99999:#{RECIPIENT}", credential.source
  end
end

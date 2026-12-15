# frozen_string_literal: true

require "test_helper"

class TestTempoChargeIntent < Minitest::Test
  CURRENCY = "0x20c0000000000000000000000000000000000000"
  HASH = "0xabc123"
  REALM = "api.example.com"
  RECIPIENT = "0x1234567890abcdef1234567890abcdef12345678"
  SENDER = "0x0000000000000000000000000000000000000001"
  CHAIN_ID = Mpp::Methods::Tempo::Defaults::CHAIN_ID
  SOURCE_ADDR = "0x00000000000000000000000000000000000000aa"
  RELAYER = "0x00000000000000000000000000000000000000bb"

  def setup
    @intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test")
  end

  def test_hash_without_explicit_memo_accepts_challenge_bound_attribution_memo
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: "challenge-123"
    )

    receipt = receipt([transfer_log(memo: memo), transfer_log])

    result = verify_hash(receipt, challenge_id: "challenge-123")

    assert_equal HASH, result.reference
  end

  def test_hash_without_explicit_memo_rejects_plain_transfer
    error = assert_raises(Mpp::VerificationError) do
      verify_hash(receipt([transfer_log]), challenge_id: "challenge-123")
    end

    assert_match(/memo is not bound to this challenge/, error.message)
  end

  def test_hash_without_explicit_memo_rejects_wrong_challenge_nonce
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: "challenge-abc"
    )

    error = assert_raises(Mpp::VerificationError) do
      verify_hash(receipt([transfer_log(memo: memo), transfer_log]), challenge_id: "challenge-xyz")
    end

    assert_match(/memo is not bound to this challenge/, error.message)
  end

  def test_hash_without_explicit_memo_rejects_wrong_realm
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: "other.example.com",
      challenge_id: "challenge-123"
    )

    error = assert_raises(Mpp::VerificationError) do
      verify_hash(receipt([transfer_log(memo: memo), transfer_log]), challenge_id: "challenge-123")
    end

    assert_match(/memo is not bound to this challenge/, error.message)
  end

  def test_hash_receipt_matches_each_split_in_any_log_order
    splits = [
      {"amount" => "0300", "recipient" => SOURCE_ADDR},
      {"amount" => "0200", "recipient" => RELAYER}
    ]
    request = request_hash.merge("amount" => "01000", "methodDetails" => {"splits" => splits})
    logs = [
      transfer_log(recipient: RELAYER, amount: 200),
      transfer_log(recipient: RECIPIENT, amount: 500),
      transfer_log(memo: bound_memo, recipient: RECIPIENT, amount: 500),
      transfer_log(recipient: SOURCE_ADDR, amount: 300)
    ]

    assert_equal HASH, verify_hash(receipt(logs), challenge_id: "challenge-123", request: request).reference
  end

  def test_hash_receipt_rejects_missing_or_redirected_split
    splits = [{"amount" => "300", "recipient" => SOURCE_ADDR}]
    request = request_hash.merge("methodDetails" => {"splits" => splits})
    primary = [transfer_log(recipient: RECIPIENT, amount: 700),
      transfer_log(memo: bound_memo, recipient: RECIPIENT, amount: 700)]

    assert_raises(Mpp::VerificationError) do
      verify_hash(receipt(primary), challenge_id: "challenge-123", request: request)
    end
    redirected = [transfer_log(recipient: RECIPIENT, amount: 1000),
      transfer_log(memo: bound_memo, recipient: RECIPIENT, amount: 1000)]
    assert_raises(Mpp::VerificationError) do
      verify_hash(receipt(redirected), challenge_id: "challenge-123", request: request)
    end
  end

  def test_hash_receipt_does_not_count_paired_memo_as_another_transfer
    request = request_hash.merge("methodDetails" => {
      "splits" => [{"amount" => "500", "recipient" => RECIPIENT}]
    })
    logs = [transfer_log(recipient: RECIPIENT, amount: 500),
      transfer_log(memo: bound_memo, recipient: RECIPIENT, amount: 500)]

    assert_raises(Mpp::VerificationError) do
      verify_hash(receipt(logs), challenge_id: "challenge-123", request: request)
    end
  end

  def test_hash_receipt_parses_total_amount_as_decimal
    request = request_hash.merge("amount" => "0001000")
    logs = [transfer_log, transfer_log(memo: bound_memo)]

    assert_equal HASH, verify_hash(receipt(logs), challenge_id: "challenge-123", request: request).reference
  end

  def test_initialize_rejects_nil_store
    error = assert_raises(ArgumentError) do
      Mpp::Methods::Tempo::ChargeIntent.new(store: nil)
    end

    assert_match(/store is required/, error.message)
  end

  def test_default_store_rejects_hash_replay
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: "challenge-123"
    )
    receipt_data = receipt([transfer_log(memo: memo)])

    first = verify_hash(receipt_data, challenge_id: "challenge-123")
    assert_equal HASH, first.reference

    error = assert_raises(Mpp::VerificationError) do
      verify_hash(receipt_data, challenge_id: "challenge-123")
    end
    assert_match(/Transaction hash already used/, error.message)
  end

  def test_default_server_blocks_hash_credential_replay
    server = Mpp.create(
      method: Mpp::Methods::Tempo.tempo(
        chain_id: Mpp::Methods::Tempo::Defaults::TESTNET_CHAIN_ID,
        currency: Mpp::Methods::Tempo::Defaults::PATH_USD,
        recipient: RECIPIENT,
        intents: {"charge" => Mpp::Methods::Tempo::ChargeIntent.new}
      ),
      realm: REALM,
      secret_key: "test-secret"
    )
    challenge = server.charge(nil, "0.01", description: "Paid endpoint")
    assert_instance_of Mpp::Challenge, challenge

    amount = Integer(challenge.request["amount"])
    memo = Mpp::Methods::Tempo::Attribution.encode(server_id: REALM, challenge_id: challenge.id)
    tx_hash = "0x#{"ab" * 32}"
    receipt_data = {
      "status" => "0x1",
      "from" => SENDER,
      "logs" => [{
        "address" => Mpp::Methods::Tempo::Defaults::PATH_USD,
        "topics" => [
          Mpp::Methods::Tempo::TRANSFER_WITH_MEMO_TOPIC,
          topic_address(SENDER),
          topic_address(RECIPIENT),
          memo
        ],
        "data" => "0x#{amount.to_s(16).rjust(64, "0")}"
      }]
    }
    auth = Mpp::Credential.new(
      challenge: challenge.to_echo,
      payload: {"type" => "hash", "hash" => tx_hash}
    ).to_authorization

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      assert_equal "eth_getTransactionReceipt", method
      assert_equal [tx_hash], params
      receipt_data
    }) do
      _credential, paid = server.charge(auth, "0.01", description: "Paid endpoint")
      assert_equal tx_hash, paid.reference

      error = assert_raises(Mpp::VerificationError) do
        server.charge(auth, "0.01", description: "Paid endpoint")
      end
      assert_match(/Transaction hash already used/, error.message)
    end
  end

  def test_transaction_credential_replay_rejected_after_success
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: challenge_id
    )
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << [method, params]

      case method
      when "eth_sendRawTransaction"
        assert_equal [raw_tx], params
        assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get("mpp:charge:#{tx_hash.downcase}")
        tx_hash
      when "eth_getTransactionReceipt"
        assert_equal [tx_hash], params
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      first = intent.verify(credential, request_hash)
      assert_equal tx_hash, first.reference

      error = assert_raises(Mpp::VerificationError) do
        intent.verify(credential, request_hash)
      end
      assert_match(/Transaction hash already used/, error.message)
    end

    methods = calls.map(&:first)
    assert_equal 1, methods.count("eth_sendRawTransaction")
    assert_equal 1, methods.count("eth_getTransactionReceipt")
  end

  def test_default_store_rejects_transaction_replay
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: challenge_id
    )
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test")
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      case method
      when "eth_sendRawTransaction"
        tx_hash
      when "eth_getTransactionReceipt"
        assert_equal [tx_hash], params
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      first = intent.verify(credential, request_hash)
      assert_equal tx_hash, first.reference

      error = assert_raises(Mpp::VerificationError) do
        intent.verify(credential, request_hash)
      end
      assert_match(/Transaction hash already used/, error.message)
    end
  end

  def test_transaction_credential_duplicate_pending_raises_pending_without_rebroadcast
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    challenge_id = "challenge-123"
    store = Mpp::MemoryStore.new
    store.put("mpp:charge:#{tx_hash.downcase}", Mpp::Methods::Tempo::TRANSACTION_PENDING)
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << [method, params]

      case method
      when "eth_getTransactionReceipt"
        assert_equal [tx_hash], params
        nil
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      intent.stub(:sleep, ->(*_) {}) do
        error = assert_raises(Mpp::TransactionPendingError) do
          intent.verify(credential, request_hash)
        end
        assert_match(/pending/, error.message)
      end
    end

    methods = calls.map(&:first)
    assert_equal 0, methods.count("eth_sendRawTransaction")
    assert_equal Mpp::Methods::Tempo::MAX_RECEIPT_RETRY_ATTEMPTS,
      methods.count("eth_getTransactionReceipt")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get("mpp:charge:#{tx_hash.downcase}")
  end

  def test_concurrent_pending_retry_settles_only_once
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: challenge_id
    )
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    concurrent_result = nil
    raced = false
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << [method, params]

      case method
      when "eth_sendRawTransaction"
        tx_hash
      when "eth_getTransactionReceipt"
        unless raced
          raced = true
          concurrent_result = intent.verify(credential, request_hash)
        end
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      error = assert_raises(Mpp::VerificationError) do
        intent.verify(credential, request_hash)
      end
      assert_match(/Transaction hash already used/, error.message)
    end

    assert_equal tx_hash, concurrent_result.reference
    assert_equal 1, calls.map(&:first).count("eth_sendRawTransaction")
  end

  def test_concurrent_transactions_rebased_to_same_chain_hash_settle_only_once
    raw_tx = "0xabcdef1234567890"
    other_raw_tx = "0xabcdef1234567891"
    chain_hash = "0x#{"12" * 32}"
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: challenge_id
    )
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => chain_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    other_credential = transaction_credential(other_raw_tx, challenge_id: challenge_id)
    concurrent_result = nil
    raced = false

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      case method
      when "eth_sendRawTransaction"
        chain_hash
      when "eth_getTransactionReceipt"
        assert_equal [chain_hash], params
        unless raced
          raced = true
          concurrent_result = intent.verify(other_credential, request_hash)
        end
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      error = assert_raises(Mpp::VerificationError) do
        intent.verify(credential, request_hash)
      end
      assert_match(/Transaction hash already used/, error.message)
    end

    assert_equal chain_hash, concurrent_result.reference
  end

  def test_transaction_credential_recovers_receipt_after_ambiguous_broadcast_error
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: challenge_id
    )
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << [method, params]

      case method
      when "eth_sendRawTransaction"
        assert_equal [raw_tx], params
        raise "already known"
      when "eth_getTransactionReceipt"
        assert_equal [tx_hash], params
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      result = intent.verify(credential, request_hash)
      assert_equal tx_hash, result.reference

      error = assert_raises(Mpp::VerificationError) do
        intent.verify(credential, request_hash)
      end
      assert_match(/Transaction hash already used/, error.message)
    end

    methods = calls.map(&:first)
    assert_equal 1, methods.count("eth_sendRawTransaction")
    assert_equal 1, methods.count("eth_getTransactionReceipt")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{tx_hash.downcase}")
  end

  def test_transaction_credential_recovers_confirmed_charge_after_unrecognized_rpc_error
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    memo = Mpp::Methods::Tempo::Attribution.encode(server_id: REALM, challenge_id: "challenge-123")
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << [method, params]
      case method
      when "eth_sendRawTransaction"
        raise "Broadcast reply unavailable"
      when "eth_getTransactionReceipt"
        assert_equal [tx_hash], params
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      assert_equal tx_hash, intent.verify(credential, request_hash).reference
      assert_raises(Mpp::VerificationError) { intent.verify(credential, request_hash) }
    end

    assert_equal 1, calls.count { |method, _| method == "eth_sendRawTransaction" }
    assert_equal 1, calls.count { |method, _| method == "eth_getTransactionReceipt" }
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{tx_hash}")
  end

  def test_transaction_credential_recovers_using_canonical_recovery_id_hash
    raw_tx = signed_transaction
    assert_match(/0[01]\z/, raw_tx)
    canonical_tx = raw_tx.sub(/00\z/, "1b").sub(/01\z/, "1c")
    tx_hash = raw_transaction_hash(canonical_tx)
    refute_equal raw_transaction_hash(raw_tx), tx_hash
    memo = Mpp::Methods::Tempo::Attribution.encode(server_id: REALM, challenge_id: "challenge-123")
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << method
      case method
      when "eth_sendRawTransaction"
        assert_equal [canonical_tx], params
        raise "Broadcast reply unavailable"
      when "eth_getTransactionReceipt"
        assert_equal [tx_hash], params
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      assert_equal tx_hash, intent.verify(credential, request_hash).reference
      assert_raises(Mpp::VerificationError) { intent.verify(credential, request_hash) }
    end

    assert_equal 1, calls.count("eth_sendRawTransaction")
    assert_equal 1, calls.count("eth_getTransactionReceipt")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{tx_hash}")
  end

  def test_sponsored_transaction_recovers_using_the_final_cosigned_hash
    raw_tx = signed_transaction(awaiting_fee_payer: true)
    sponsor = Mpp::Methods::Tempo::Account.from_key("0x#{"22" * 32}")
    payer = Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}")
    Mpp::Methods::Tempo.tempo(
      intents: {"charge" => @intent}, fee_payer: sponsor,
      fee_payer_allowed_fee_tokens: [CURRENCY], fee_token: CURRENCY
    )
    request = request_hash.merge("methodDetails" => {"feePayer" => true, "chainId" => CHAIN_ID})
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    final_hash = nil
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << method
      case method
      when "tempo_simulateV1"
        {"blocks" => [{"calls" => [{"status" => "0x1"}]}]}
      when "eth_sendRawTransaction"
        final_tx = params.fetch(0)
        assert final_tx.start_with?("0x76")
        final_hash = raw_transaction_hash(final_tx)
        refute_equal raw_transaction_hash(raw_tx), final_hash
        raise "Broadcast reply unavailable"
      when "eth_getTransactionReceipt"
        assert_equal [final_hash], params
        receipt([transfer_log(memo: bound_memo, from: payer.address)]).merge(
          "from" => payer.address, "transactionHash" => final_hash
        )
      else
        flunk "unexpected RPC method: #{method}"
      end
    }) do
      result = @intent.verify(credential, request)
      assert_equal final_hash, result.reference
      error = assert_raises(Mpp::VerificationError) { @intent.verify(credential, request) }
      assert_match(/Transaction hash already used/, error.message)
    end

    assert_equal %w[tempo_simulateV1 eth_sendRawTransaction eth_getTransactionReceipt], calls
  end

  def test_transaction_credential_keeps_reservation_when_unrecognized_rpc_error_has_no_receipt
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    memo = Mpp::Methods::Tempo::Attribution.encode(server_id: REALM, challenge_id: "challenge-123")
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    calls = []
    receipt_available = false

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, _params) {
      calls << method
      case method
      when "eth_sendRawTransaction"
        raise "Broadcast reply unavailable"
      when "eth_getTransactionReceipt"
        receipt_available ? receipt_data : nil
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      intent.stub(:sleep, ->(*_) {}) do
        error = assert_raises(Mpp::TransactionPendingError) { intent.verify(credential, request_hash) }
        assert_equal "Broadcast reply unavailable", error.cause.message
      end
      assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get("mpp:charge:#{tx_hash}")

      receipt_available = true
      assert_equal tx_hash, intent.verify(credential, request_hash).reference
    end

    assert_equal 1, calls.count("eth_sendRawTransaction")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{tx_hash}")
  end

  def test_transaction_credential_rejects_receipt_without_matching_hash_after_rpc_error
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")

    [{}, {"transactionHash" => "0x#{"12" * 32}"}].each do |hash_field|
      receipt_data = receipt([transfer_log(memo: bound_memo)]).merge(hash_field)
      store = Mpp::MemoryStore.new
      intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
      calls = []
      Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, _params) {
        calls << method
        case method
        when "eth_sendRawTransaction"
          raise "Broadcast reply unavailable"
        when "eth_getTransactionReceipt"
          receipt_data
        else
          flunk "unexpected RPC method: #{method}"
        end
      }) do
        # Neither the initial recovery nor a retry may settle an unrelated receipt.
        2.times do
          error = assert_raises(Mpp::VerificationError) { intent.verify(credential, request_hash) }
          assert_match(/receipt hash does not match/, error.message)
        end
      end

      assert_equal %w[eth_sendRawTransaction eth_getTransactionReceipt eth_getTransactionReceipt], calls
      assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get("mpp:charge:#{tx_hash}")
    end
  end

  def test_transaction_credential_keeps_reservation_when_receipt_lookup_fails
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    calls = []
    receipt_data = receipt([transfer_log(memo: bound_memo)]).merge("transactionHash" => tx_hash)
    receipt_available = false

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, _params) {
      calls << method
      case method
      when "eth_sendRawTransaction"
        raise "Broadcast reply unavailable"
      when "eth_getTransactionReceipt"
        raise "Receipt lookup unavailable" unless receipt_available

        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      error = assert_raises(Mpp::TransactionPendingError) { intent.verify(credential, request_hash) }
      assert_match(/receipt lookup failed/, error.message)
      assert_equal "Broadcast reply unavailable", error.cause.message
      assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get("mpp:charge:#{tx_hash}")

      receipt_available = true
      assert_equal tx_hash, intent.verify(credential, request_hash).reference
    end

    assert_equal 1, calls.count("eth_sendRawTransaction")
    assert_equal 2, calls.count("eth_getTransactionReceipt")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{tx_hash}")
  end

  def test_transaction_credential_releases_reservation_on_definitive_broadcast_failure
    raw_tx = "0xabcdef1234567890"
    tx_hash = raw_transaction_hash(raw_tx)
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: challenge_id
    )
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => tx_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    fail_broadcast = true
    receipt_available = false
    calls = []

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << [method, params]

      case method
      when "eth_sendRawTransaction"
        assert_equal [raw_tx], params
        if fail_broadcast
          fail_broadcast = false
          raise "insufficient funds"
        end
        tx_hash
      when "eth_getTransactionReceipt"
        assert_equal [tx_hash], params
        receipt_available ? receipt_data : nil
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      error = assert_raises(Mpp::VerificationError) do
        intent.verify(credential, request_hash)
      end
      assert_match(/Transaction submission failed: insufficient funds/, error.message)
      assert_nil store.get("mpp:charge:#{tx_hash.downcase}")

      receipt_available = true
      receipt = intent.verify(credential, request_hash)
      assert_equal tx_hash, receipt.reference
    end

    methods = calls.map(&:first)
    assert_equal 2, methods.count("eth_sendRawTransaction")
    assert_equal 2, methods.count("eth_getTransactionReceipt")
  end

  def test_transaction_credential_rebases_reservation_when_rpc_hash_differs
    raw_tx = "0xabcdef1234567890"
    local_hash = raw_transaction_hash(raw_tx)
    chain_hash = "0x#{"12" * 32}"
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(
      server_id: REALM,
      challenge_id: challenge_id
    )
    receipt_data = receipt([transfer_log(memo: memo)]).merge("transactionHash" => chain_hash)
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      case method
      when "eth_sendRawTransaction"
        assert_equal [raw_tx], params
        chain_hash
      when "eth_getTransactionReceipt"
        assert_equal [chain_hash], params
        receipt_data
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      result = intent.verify(credential, request_hash)
      assert_equal chain_hash, result.reference
    end

    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{local_hash.downcase}")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{chain_hash.downcase}")
  end

  def test_transaction_credential_retries_pending_receipt_with_canonical_hash
    raw_tx = "0xabcdef1234567890"
    local_hash = raw_transaction_hash(raw_tx)
    chain_hash = "0x#{"12" * 32}"
    challenge_id = "challenge-123"
    memo = Mpp::Methods::Tempo::Attribution.encode(server_id: REALM, challenge_id: challenge_id)
    receipt_data = receipt([transfer_log(memo: memo)])
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    receipt_available = false
    broadcasts = 0

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      case method
      when "eth_sendRawTransaction"
        broadcasts += 1
        chain_hash
      when "eth_getTransactionReceipt"
        assert_equal [chain_hash], params
        receipt_data if receipt_available
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      intent.stub(:sleep, ->(*_) {}) do
        assert_raises(Mpp::TransactionPendingError) { intent.verify(credential, request_hash) }
      end

      receipt_available = true
      # A new intent must recover using only the shared store.
      retry_intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
      assert_equal chain_hash, retry_intent.verify(credential, request_hash).reference
      assert_raises(Mpp::VerificationError) { retry_intent.verify(credential, request_hash) }
      hash_proof = Mpp::Credential.new(challenge: credential.challenge,
        payload: {"type" => "hash", "hash" => chain_hash})
      assert_raises(Mpp::VerificationError) { retry_intent.verify(hash_proof, request_hash) }
    end

    assert_equal 1, broadcasts
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{local_hash}")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{chain_hash}")
  end

  def test_pending_retry_rejects_consumed_canonical_hash
    raw_tx = "0xabcdef1234567890"
    raw_key = "mpp:charge:#{raw_transaction_hash(raw_tx)}"
    chain_hash = "0x#{"12" * 32}"
    store = Mpp::MemoryStore.new
    store.put(raw_key, Mpp::Methods::Tempo::TRANSACTION_PENDING)
    store.put("#{raw_key}:canonical", chain_hash)
    store.put("mpp:charge:#{chain_hash}", Mpp::Methods::Tempo::TRANSACTION_VERIFIED)
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(*_) { flunk "consumed transaction must not be polled or rebroadcast" }) do
      error = assert_raises(Mpp::VerificationError) { intent.verify(credential, request_hash) }
      assert_match(/Transaction hash already used/, error.message)
    end

    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get(raw_key)
  end

  def test_rebase_keeps_raw_claim_while_canonical_is_pending
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    raw_hash = "0x#{"ab" * 32}"
    chain_hash = "0x#{"cd" * 32}"
    raw_key = "mpp:charge:#{raw_hash}"
    store.put(raw_key, Mpp::Methods::Tempo::TRANSACTION_PENDING)

    canonical_key, canonical = intent.send(
      :rebase_reservation_to_chain_hash, raw_key, raw_hash, chain_hash
    )

    assert_equal "mpp:charge:#{chain_hash}", canonical_key
    assert_equal chain_hash, canonical
    assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get(raw_key)
    assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get(canonical_key)
  end

  def test_transaction_credential_rejects_rpc_hash_already_claimed
    raw_tx = "0xabcdef1234567890"
    local_hash = raw_transaction_hash(raw_tx)
    chain_hash = "0x#{"12" * 32}"
    challenge_id = "challenge-123"
    store = Mpp::MemoryStore.new
    store.put("mpp:charge:#{chain_hash}", Mpp::Methods::Tempo::TRANSACTION_VERIFIED)
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      case method
      when "eth_sendRawTransaction"
        chain_hash
      else
        raise "unexpected RPC method: #{method}"
      end
    }) do
      error = assert_raises(Mpp::VerificationError) do
        intent.verify(credential, request_hash)
      end
      assert_match(/Transaction hash already used/, error.message)
    end

    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{local_hash.downcase}")
    assert_equal Mpp::Methods::Tempo::TRANSACTION_VERIFIED, store.get("mpp:charge:#{chain_hash}")
  end

  def test_transaction_credential_releases_reservation_on_simulation_failure
    raw_tx = signed_transaction(awaiting_fee_payer: true)
    challenge_id = "challenge-123"
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    tx_hash = raw_transaction_hash(intent.send(:canonicalize_transaction, raw_tx))
    Mpp::Methods::Tempo.tempo(intents: {"charge" => intent}, fee_payer: Object.new, fee_payer_allowed_fee_tokens: [CURRENCY])
    credential = transaction_credential(raw_tx, challenge_id: challenge_id)
    request = request_hash.merge("methodDetails" => {"feePayer" => true, "chainId" => CHAIN_ID})
    calls = []

    cosign = lambda do |submitted_raw_tx, _fee_token, request: nil, challenge: nil|
      assert_equal raw_tx, submitted_raw_tx
      assert request
      assert challenge
      [submitted_raw_tx, {"simulate" => true}]
    end
    simulate = lambda do |_simulate_payload, _rpc_url|
      assert_equal Mpp::Methods::Tempo::TRANSACTION_PENDING, store.get("mpp:charge:#{tx_hash.downcase}")
      raise Mpp::VerificationError, "simulation failed"
    end

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      calls << [method, params]
      raise "unexpected RPC method: #{method}"
    }) do
      intent.stub(:cosign_as_fee_payer, cosign) do
        intent.stub(:simulate_before_broadcast, simulate) do
          error = assert_raises(Mpp::VerificationError) do
            intent.verify(credential, request)
          end
          assert_match(/simulation failed/, error.message)
        end
      end
    end

    assert_empty calls
    assert_nil store.get("mpp:charge:#{tx_hash.downcase}")
  end

  def test_proof_credential_replay_rejected
    account = Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}")
    chain_id = 4217
    challenge_id = "challenge-proof-123"

    signature = Mpp::Methods::Tempo::Proof.sign(
      account: account,
      chain_id: chain_id,
      challenge_id: challenge_id,
      realm: REALM
    )

    credential = Mpp::Credential.new(
      challenge: Mpp::ChallengeEcho.new(
        id: challenge_id,
        realm: REALM,
        method: "tempo",
        intent: "charge",
        request: ""
      ),
      payload: {"type" => "proof", "signature" => signature},
      source: Mpp::Methods::Tempo::Proof.source(address: account.address, chain_id: chain_id)
    )

    request = {
      "amount" => "0",
      "currency" => CURRENCY,
      "recipient" => RECIPIENT,
      "methodDetails" => {"chainId" => chain_id}
    }

    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)

    # First submission succeeds and records the proof under its challenge id.
    receipt = intent.verify(credential, request)
    assert_equal challenge_id, receipt.reference
    assert store.get("mpp:proof:#{challenge_id}")

    # Replaying the identical credential is rejected.
    error = assert_raises(Mpp::VerificationError) do
      intent.verify(credential, request)
    end
    assert_match(/already been used/, error.message)
  end

  def test_default_store_rejects_proof_replay
    account = Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}")
    chain_id = 4217
    challenge_id = "challenge-proof-default"

    signature = Mpp::Methods::Tempo::Proof.sign(
      account: account,
      chain_id: chain_id,
      challenge_id: challenge_id,
      realm: REALM
    )

    credential = Mpp::Credential.new(
      challenge: Mpp::ChallengeEcho.new(
        id: challenge_id,
        realm: REALM,
        method: "tempo",
        intent: "charge",
        request: ""
      ),
      payload: {"type" => "proof", "signature" => signature},
      source: Mpp::Methods::Tempo::Proof.source(address: account.address, chain_id: chain_id)
    )

    request = {
      "amount" => "0",
      "currency" => CURRENCY,
      "recipient" => RECIPIENT,
      "methodDetails" => {"chainId" => chain_id}
    }

    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test")

    receipt = intent.verify(credential, request)
    assert_equal challenge_id, receipt.reference

    error = assert_raises(Mpp::VerificationError) do
      intent.verify(credential, request)
    end
    assert_match(/already been used/, error.message)
  end

  def test_transaction_accepts_source_matching_transfer_sender
    raw_tx = "0xabcdef"
    tx_hash = raw_transaction_hash(raw_tx)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123", source: did_pkh(CHAIN_ID, SENDER))
    receipt_data = receipt([transfer_log(memo: bound_memo)]).merge("from" => RELAYER, "transactionHash" => tx_hash)
    rpc = Minitest::Mock.new
    rpc.expect(:call, tx_hash, [@intent.rpc_url, "eth_sendRawTransaction", [raw_tx]])
    rpc.expect(:call, receipt_data, [@intent.rpc_url, "eth_getTransactionReceipt", [tx_hash]])
    Mpp::Methods::Tempo::Rpc.stub(:call, rpc) do
      assert_equal tx_hash, @intent.verify(credential, request_hash).reference
    end
    rpc.verify
  end

  def test_transaction_rejects_source_differing_from_transfer_sender
    raw_tx = "0xabcdef"
    tx_hash = raw_transaction_hash(raw_tx)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123", source: did_pkh(CHAIN_ID, SOURCE_ADDR))
    receipt_data = receipt([transfer_log(memo: bound_memo)]).merge("transactionHash" => tx_hash)
    rpc = Minitest::Mock.new
    rpc.expect(:call, tx_hash, [@intent.rpc_url, "eth_sendRawTransaction", [raw_tx]])
    rpc.expect(:call, receipt_data, [@intent.rpc_url, "eth_getTransactionReceipt", [tx_hash]])
    Mpp::Methods::Tempo::Rpc.stub(:call, rpc) do
      error = assert_raises(Mpp::VerificationError) { @intent.verify(credential, request_hash) }
      assert_match(/Transfer log/, error.message)
    end
    rpc.verify
  end

  def test_transaction_rejects_invalid_source_before_broadcast
    ["not-a-did", did_pkh(1, SENDER)].each do |source|
      credential = transaction_credential("0xabcdef", challenge_id: "challenge-123", source: source)
      Mpp::Methods::Tempo::Rpc.stub(:call, ->(*_) { flunk "invalid source must not reach RPC" }) do
        assert_raises(Mpp::VerificationError) { @intent.validate(credential, request_hash) }
        assert_raises(Mpp::VerificationError) { @intent.broadcast(credential, request_hash) }
      end
    end
  end

  def test_parse_credential_source_absent_is_nil
    assert_nil @intent.send(:parse_credential_source, nil, CHAIN_ID)
  end

  def test_parse_credential_source_valid_returns_address
    source = did_pkh(CHAIN_ID, SOURCE_ADDR)
    assert_equal SOURCE_ADDR, @intent.send(:parse_credential_source, source, CHAIN_ID)
  end

  def test_parse_credential_source_chain_mismatch_rejected
    error = assert_raises(Mpp::VerificationError) do
      @intent.send(:parse_credential_source, did_pkh(1, SOURCE_ADDR), CHAIN_ID)
    end
    assert_match(/Credential source is invalid/, error.message)
  end

  def test_parse_credential_source_accepts_string_chain_id
    source = did_pkh(CHAIN_ID, SOURCE_ADDR)
    assert_equal SOURCE_ADDR, @intent.send(:parse_credential_source, source, CHAIN_ID.to_s)
  end

  def test_parse_credential_source_rejects_non_numeric_chain_id
    error = assert_raises(Mpp::VerificationError) do
      @intent.send(:parse_credential_source, did_pkh(CHAIN_ID, SOURCE_ADDR), "not-a-number")
    end
    assert_match(/Credential source is invalid/, error.message)
  end

  def test_parse_credential_source_rejects_malformed_variants
    [
      "not-a-valid-did",
      "did:pkh:solana:#{CHAIN_ID}:#{SOURCE_ADDR}",
      "did:pkh:eip155:04217:#{SOURCE_ADDR}",
      "did:pkh:eip155:not-a-number:#{SOURCE_ADDR}",
      "did:pkh:eip155:#{CHAIN_ID}:extra:#{SOURCE_ADDR}",
      "did:pkh:eip155:#{CHAIN_ID}:not-an-address"
    ].each do |source|
      error = assert_raises(Mpp::VerificationError, "case: #{source}") do
        @intent.send(:parse_credential_source, source, CHAIN_ID)
      end
      assert_match(/Credential source is invalid/, error.message, "case: #{source}")
    end
  end

  def test_hash_accepts_source_matching_transfer_sender
    receipt = receipt([transfer_log(memo: bound_memo, from: SOURCE_ADDR)])
    result = verify_hash_source(receipt, source: did_pkh(CHAIN_ID, SOURCE_ADDR))
    assert_equal HASH, result.reference
  end

  def test_hash_accepts_source_when_receipt_sender_differs
    # Relayer submitted the tx (receipt.from = RELAYER) but the transfer is
    # from the declared source.
    receipt = {"status" => "0x1", "from" => RELAYER,
               "logs" => [transfer_log(memo: bound_memo, from: SOURCE_ADDR)]}
    result = verify_hash_source(receipt, source: did_pkh(CHAIN_ID, SOURCE_ADDR))
    assert_equal HASH, result.reference
  end

  def test_hash_rejects_source_differing_from_transfer_sender
    receipt = receipt([transfer_log(memo: bound_memo, from: RELAYER)])
    error = assert_raises(Mpp::VerificationError) do
      verify_hash_source(receipt, source: did_pkh(CHAIN_ID, SOURCE_ADDR))
    end
    assert_match(/must contain a Transfer log/, error.message)
  end

  def test_hash_validate_sender_override_allows_mismatch
    seen = {}
    intent = Mpp::Methods::Tempo::ChargeIntent.new(
      rpc_url: "https://rpc.example.test",
      validate_sender: ->(expected_sender:, sender:, source:) {
        seen = {expected_sender: expected_sender, sender: sender, source: source}
        true
      }
    )
    receipt = receipt([transfer_log(memo: bound_memo, from: RELAYER)])
    result = verify_hash_source(receipt, source: did_pkh(CHAIN_ID, SOURCE_ADDR), intent: intent)

    assert_equal HASH, result.reference
    assert_equal SOURCE_ADDR.downcase, seen[:expected_sender].downcase
    assert_equal RELAYER.downcase, seen[:sender].downcase
    assert_equal did_pkh(CHAIN_ID, SOURCE_ADDR), seen[:source]
  end

  def test_hash_validate_sender_returning_false_rejects
    intent = Mpp::Methods::Tempo::ChargeIntent.new(
      rpc_url: "https://rpc.example.test",
      validate_sender: ->(expected_sender:, sender:, source:) { false }
    )
    receipt = receipt([transfer_log(memo: bound_memo, from: RELAYER)])
    error = assert_raises(Mpp::VerificationError) do
      verify_hash_source(receipt, source: did_pkh(CHAIN_ID, SOURCE_ADDR), intent: intent)
    end
    assert_match(/must contain a Transfer log/, error.message)
  end

  def test_hash_no_source_ignores_validate_sender_override
    # With no declared source the override must not apply: a transfer whose
    # sender differs from receipt["from"] must still be rejected even if the
    # callback would authorize it.
    intent = Mpp::Methods::Tempo::ChargeIntent.new(
      rpc_url: "https://rpc.example.test",
      validate_sender: ->(expected_sender:, sender:, source:) { true }
    )
    # receipt["from"] is SENDER, but the transfer log is from RELAYER.
    receipt = receipt([transfer_log(memo: bound_memo, from: RELAYER)])
    error = assert_raises(Mpp::VerificationError) do
      verify_hash_source(receipt, source: nil, intent: intent)
    end
    assert_match(/must contain a Transfer log/, error.message)
  end

  def test_hash_rejects_source_from_different_chain
    receipt = receipt([transfer_log(memo: bound_memo, from: SOURCE_ADDR)])
    error = assert_raises(Mpp::VerificationError) do
      verify_hash_source(receipt, source: did_pkh(1, SOURCE_ADDR))
    end
    assert_match(/Credential source is invalid/, error.message)
  end

  def test_hash_validate_sender_not_called_when_sender_matches
    intent = Mpp::Methods::Tempo::ChargeIntent.new(
      rpc_url: "https://rpc.example.test",
      validate_sender: ->(expected_sender:, sender:, source:) { raise "must not be called" }
    )
    receipt = receipt([transfer_log(memo: bound_memo, from: SOURCE_ADDR)])
    result = verify_hash_source(receipt, source: did_pkh(CHAIN_ID, SOURCE_ADDR), intent: intent)
    assert_equal HASH, result.reference
  end

  def test_hash_validate_sender_not_called_for_non_candidate_logs
    intent = Mpp::Methods::Tempo::ChargeIntent.new(
      rpc_url: "https://rpc.example.test",
      validate_sender: ->(expected_sender:, sender:, source:) { raise "must not be called" }
    )
    # First log has a wrong sender and a non-matching amount (non-candidate);
    # second log matches fully, so the callback is never reached.
    receipt = receipt([
      transfer_log(memo: bound_memo, from: RELAYER).merge("data" => "0x#{1.to_s(16).rjust(64, "0")}"),
      transfer_log(memo: bound_memo, from: SOURCE_ADDR)
    ])
    credential = Mpp::Credential.new(
      challenge: Mpp::ChallengeEcho.new(id: "challenge-123", realm: REALM, method: "tempo",
        intent: "charge", request: ""),
      payload: {"type" => "hash", "hash" => HASH},
      source: did_pkh(CHAIN_ID, SOURCE_ADDR)
    )
    result = Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, _method, _params) { receipt }) do
      intent.verify(credential, request_hash)
    end
    assert_equal HASH, result.reference
  end

  def test_hash_malformed_source_does_not_consume_hash
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    receipt = receipt([transfer_log(memo: bound_memo, from: SOURCE_ADDR)])

    # Malformed source is rejected before the hash is reserved.
    assert_raises(Mpp::VerificationError) do
      verify_hash_source(receipt, source: "not-a-valid-did", intent: intent)
    end
    assert_nil store.get("mpp:charge:#{HASH.downcase}")

    # A valid retry then succeeds.
    result = verify_hash_source(receipt, source: did_pkh(CHAIN_ID, SOURCE_ADDR), intent: intent)
    assert_equal HASH, result.reference
  end

  def test_hash_validation_does_not_consume_payment
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = hash_credential
    Mpp::Methods::Tempo::Rpc.stub(:call, receipt([transfer_log(memo: bound_memo)])) do
      2.times do
        validation = intent.validate(credential, request_hash)
        assert_instance_of Mpp::Validation, validation
        assert_equal "tempo", validation.method
        assert_equal "charge", validation.intent
        assert_equal({mode: "push"}, validation.details)
        assert_same credential, validation.credential
      end
      assert_nil store.get("mpp:charge:#{HASH}")
      assert_equal HASH, intent.broadcast(credential, request_hash).reference
      assert_equal HASH, store.get("mpp:charge:#{HASH}")
      assert_raises(Mpp::VerificationError) { intent.broadcast(credential, request_hash) }
    end
  end

  def test_hash_broadcast_revalidates_without_consuming_invalid_payment
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    credential = hash_credential
    Mpp::Methods::Tempo::Rpc.stub(:call, receipt([transfer_log(memo: bound_memo)])) do
      assert intent.validate(credential, request_hash)
    end
    Mpp::Methods::Tempo::Rpc.stub(:call, receipt([])) do
      assert_raises(Mpp::VerificationError) { intent.broadcast(credential, request_hash) }
    end
    assert_nil store.get("mpp:charge:#{HASH}")
  end

  def test_proof_validation_does_not_consume_challenge
    account = Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}")
    challenge = hash_credential.challenge
    signature = Mpp::Methods::Tempo::Proof.sign(
      account: account, chain_id: CHAIN_ID, challenge_id: challenge.id, realm: REALM
    )
    credential = Mpp::Credential.new(
      challenge: challenge, payload: {"type" => "proof", "signature" => signature},
      source: Mpp::Methods::Tempo::Proof.source(address: account.address, chain_id: CHAIN_ID)
    )
    request = request_hash.merge("amount" => "0")
    2.times { assert @intent.validate(credential, request) }
    assert_equal challenge.id, @intent.broadcast(credential, request).reference
    assert_raises(Mpp::VerificationError) { @intent.broadcast(credential, request) }
  end

  def test_transaction_validation_rejects_wrong_chain_and_memo
    credential = transaction_credential(signed_transaction, challenge_id: "challenge-123")
    assert_raises(Mpp::VerificationError) do
      @intent.validate(credential, request_hash.merge("methodDetails" => {"chainId" => 1}))
    end
    wrong_memo = transaction_credential(signed_transaction(challenge_id: "other"), challenge_id: "challenge-123")
    assert_raises(Mpp::VerificationError) { @intent.validate(wrong_memo, request_hash) }
  end

  def test_sponsored_validation_never_signs_calls_hosted_payer_or_writes_store
    raw_tx = signed_transaction(awaiting_fee_payer: true)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    request = request_hash.merge("methodDetails" => {"chainId" => CHAIN_ID, "feePayer" => true})
    [Object.new, Mpp::Methods::Tempo::FeePayerClient.new("https://sponsor.example.test")].each do |payer|
      store = Mpp::MemoryStore.new
      intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
      Mpp::Methods::Tempo.tempo(
        intents: {"charge" => intent}, fee_payer: payer, fee_payer_allowed_fee_tokens: [CURRENCY]
      )
      2.times { assert intent.validate(credential, request) }
      assert_nil store.get("mpp:charge:#{raw_transaction_hash(raw_tx)}")
    end
  end

  def test_transaction_validation_does_not_add_rpc_or_claim_replay_state
    store = Mpp::MemoryStore.new
    intent = Mpp::Methods::Tempo::ChargeIntent.new(rpc_url: "https://rpc.example.test", store: store)
    raw_tx = signed_transaction
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    Mpp::Methods::Tempo::Rpc.stub(:call, ->(*_) { flunk "validation must not submit or simulate" }) do
      2.times { assert intent.validate(credential, request_hash) }
    end
    assert_nil store.get("mpp:charge:#{raw_transaction_hash(raw_tx)}")
  end

  def test_transaction_preflight_keeps_existing_best_effort_formats
    require "rlp"
    decoded = RLP.decode([signed_transaction[4..]].pack("H*"))
    # Preflight historically leaves signature/authorization verification to the
    # node. A split must not introduce an ECDSA-only acceptance restriction.
    decoded[-1] = "\x03".b + ("\x11".b * 85)
    decoded.insert(13, [])
    extended = "0x76#{RLP.encode(decoded).unpack1("H*")}"
    ["0xabcdef", "0x76c0", extended].each do |raw_tx|
      credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
      assert @intent.validate(credential, request_hash)
    end
  end

  def test_hosted_sponsor_does_not_inherit_local_fee_token_policy
    raw_tx = signed_transaction(awaiting_fee_payer: true)
    credential = transaction_credential(raw_tx, challenge_id: "challenge-123")
    request = request_hash.merge("methodDetails" => {"chainId" => CHAIN_ID, "feePayer" => true})
    # The local sponsor allowlist excludes the configured fee token. The
    # hosted sponsor must retain authority over its own supported fee tokens.
    Mpp::Methods::Tempo.tempo(
      intents: {"charge" => @intent}, fee_payer: "https://sponsor.example.test",
      fee_payer_allowed_fee_tokens: [Mpp::Methods::Tempo::Defaults::USDC]
    )
    assert @intent.validate(credential, request)

    Mpp::Methods::Tempo.tempo(
      intents: {"charge" => @intent}, fee_payer: Object.new,
      fee_payer_allowed_fee_tokens: [Mpp::Methods::Tempo::Defaults::USDC], fee_token: CURRENCY
    )
    error = assert_raises(Mpp::VerificationError) { @intent.validate(credential, request) }
    assert_match(/not allowed by fee payer policy/, error.message)
  end

  def test_payment_credentials_reject_zero_amount_challenges_before_rpc
    request = request_hash.merge("amount" => "0")
    credentials = [hash_credential, transaction_credential("unused", challenge_id: "challenge-123")]
    Mpp::Methods::Tempo::Rpc.stub(:call, ->(*_) { flunk "zero amount must not call RPC" }) do
      credentials.each do |credential|
        error = assert_raises(Mpp::VerificationError) { @intent.validate(credential, request) }
        assert_match(/Zero-amount challenges require a proof credential/, error.message)
        error = assert_raises(Mpp::VerificationError) { @intent.broadcast(credential, request) }
        assert_match(/Zero-amount challenges require a proof credential/, error.message)
      end
    end
  end

  def test_hash_validation_honors_supported_modes
    request = request_hash.merge("methodDetails" => {"supportedModes" => ["pull"]})
    Mpp::Methods::Tempo::Rpc.stub(:call, ->(*_) { flunk "disallowed mode must not query a receipt" }) do
      assert_raises(Mpp::VerificationError) { @intent.validate(hash_credential, request) }
    end

    allowed = request_hash.merge("methodDetails" => {"supportedModes" => ["push"]})
    logs = [transfer_log, transfer_log(memo: bound_memo)]
    Mpp::Methods::Tempo::Rpc.stub(:call, receipt(logs)) do
      assert @intent.validate(hash_credential, allowed)
    end
  end

  private

  def hash_credential
    Mpp::Credential.new(
      challenge: transaction_credential("unused", challenge_id: "challenge-123").challenge,
      payload: {"type" => "hash", "hash" => HASH}
    )
  end

  def did_pkh(chain_id, address)
    "did:pkh:eip155:#{chain_id}:#{address}"
  end

  def bound_memo
    Mpp::Methods::Tempo::Attribution.encode(server_id: REALM, challenge_id: "challenge-123")
  end

  def verify_hash_source(receipt, source:, intent: @intent, challenge_id: "challenge-123")
    credential = Mpp::Credential.new(
      challenge: Mpp::ChallengeEcho.new(
        id: challenge_id,
        realm: REALM,
        method: "tempo",
        intent: "charge",
        request: ""
      ),
      payload: {"type" => "hash", "hash" => HASH},
      source: source
    )

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, _method, _params) { receipt }) do
      intent.verify(credential, request_hash)
    end
  end

  def signed_transaction(awaiting_fee_payer: false, challenge_id: "challenge-123")
    account = Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}")
    memo = Mpp::Methods::Tempo::Attribution.encode(server_id: REALM, challenge_id: challenge_id)
    data = "0x#{Mpp::Methods::Tempo::TRANSFER_WITH_MEMO_SELECTOR}#{RECIPIENT.delete_prefix("0x").rjust(64, "0")}#{1000.to_s(16).rjust(64, "0")}#{memo.delete_prefix("0x")}"
    Mpp::Methods::Tempo::Transaction.build_signed_transfer(
      account: account, chain_id: CHAIN_ID, gas_limit: 100_000, gas_price: 1,
      nonce: 0, nonce_key: (1 << 256) - 1, currency: CURRENCY, transfer_data: data,
      valid_before: Time.now.to_i + 300, awaiting_fee_payer: awaiting_fee_payer
    ).first
  end

  def raw_transaction_hash(raw_tx)
    "0x#{Mpp::Methods::Tempo::Attribution.keccak256([raw_tx.delete_prefix("0x")].pack("H*")).unpack1("H*")}"
  end

  def transaction_credential(raw_tx, challenge_id:, source: nil)
    Mpp::Credential.new(
      challenge: Mpp::ChallengeEcho.new(
        id: challenge_id,
        realm: REALM,
        method: "tempo",
        intent: "charge",
        request: ""
      ),
      payload: {"type" => "transaction", "signature" => raw_tx},
      source: source
    )
  end

  def verify_hash(receipt, challenge_id:, request: request_hash)
    credential = Mpp::Credential.new(
      challenge: Mpp::ChallengeEcho.new(
        id: challenge_id,
        realm: REALM,
        method: "tempo",
        intent: "charge",
        request: ""
      ),
      payload: {"type" => "hash", "hash" => HASH}
    )

    Mpp::Methods::Tempo::Rpc.stub(:call, ->(_rpc_url, method, params) {
      assert_equal "eth_getTransactionReceipt", method
      assert_equal [HASH], params
      receipt
    }) do
      @intent.verify(credential, request)
    end
  end

  def request_hash
    {
      "amount" => "1000",
      "currency" => CURRENCY,
      "recipient" => RECIPIENT
    }
  end

  def receipt(logs)
    {"status" => "0x1", "from" => SENDER, "logs" => logs}
  end

  def transfer_log(memo: nil, from: SENDER, recipient: RECIPIENT, amount: 1000)
    topics = [
      memo ? Mpp::Methods::Tempo::TRANSFER_WITH_MEMO_TOPIC : Mpp::Methods::Tempo::TRANSFER_TOPIC,
      topic_address(from),
      topic_address(recipient)
    ]
    topics << memo if memo

    {
      "address" => CURRENCY,
      "topics" => topics,
      "data" => "0x#{amount.to_s(16).rjust(64, "0")}"
    }
  end

  def topic_address(address)
    "0x#{address.delete_prefix("0x").rjust(64, "0")}"
  end
end

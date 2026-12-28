# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"
require "minitest/mock"

class TestEvmCharge < Minitest::Test
  SECRET = "test-evm-secret"
  REALM = "api.example.com"
  RECIPIENT = "0x#{"0" * 39}1"
  PAYER = "0x#{"0" * 39}2"
  URL = "https://api.example.com/paid"
  FACILITATOR = "https://x402.example/facilitator"

  def setup
    @method = Mpp::Methods::Evm.charge(
      currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
      recipient: RECIPIENT,
      x402: {facilitator: FACILITATOR}
    )
    @handler = Mpp::Server::MppHandler.new(method: @method, realm: REALM, secret_key: SECRET)
  end

  def test_factory_requires_facilitator
    error = assert_raises(ArgumentError) do
      Mpp::Methods::Evm.charge(
        currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
        recipient: RECIPIENT,
        x402: {}
      )
    end
    assert_match(/facilitator/, error.message)
  end

  def test_known_asset_infers_chain_and_decimals
    assert_equal 84532, @method.chain_id
    assert_equal 6, @method.decimals
    assert_equal "evm", @method.name
  end

  def test_factory_exposes_payment_success_hook
    hook = ->(_payload) {}
    method = Mpp::Methods::Evm.charge(
      currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
      recipient: RECIPIENT,
      x402: {facilitator: FACILITATOR},
      on_payment_success: hook
    )

    assert_same hook, method.on_payment_success
  end

  def test_factory_requires_a_callable_payment_success_hook
    error = assert_raises(ArgumentError) do
      Mpp::Methods::Evm.charge(
        currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
        recipient: RECIPIENT,
        x402: {facilitator: FACILITATOR},
        on_payment_success: Object.new
      )
    end

    assert_equal "on_payment_success must be callable", error.message
  end

  def test_factory_exposes_offer_availability_hook
    seen = []
    method = Mpp::Methods::Evm.charge(
      currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
      recipient: RECIPIENT,
      x402: {facilitator: FACILITATOR},
      can_offer: lambda { |request|
        seen << request
        false
      }
    )

    refute method.can_offer?({"amount" => "10000"})
    assert_equal [{"amount" => "10000"}], seen
    assert @method.can_offer?({"amount" => "10000"})
  end

  def test_factory_requires_a_callable_offer_availability_hook
    error = assert_raises(ArgumentError) do
      Mpp::Methods::Evm.charge(
        currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
        recipient: RECIPIENT,
        x402: {facilitator: FACILITATOR},
        can_offer: Object.new
      )
    end

    assert_equal "can_offer must be callable", error.message
  end

  def test_charge_returns_native_challenge
    result = @handler.charge(nil, "0.01")

    assert_instance_of Mpp::Challenge, result
    assert_equal "evm", result.method
    assert_equal "charge", result.intent
    assert_equal "10000", result.request["amount"]
    assert_equal 84532, result.request.dig("methodDetails", "chainId")
    assert_equal ["authorization"], result.request.dig("methodDetails", "credentialTypes")
  end

  def test_challenge_response_includes_payment_required
    challenge = @handler.charge(nil, "0.01")
    response = @handler.challenge_response(challenge, url: URL, http_method: "GET")

    assert_equal 402, response["status"]
    encoded = response["headers"]["PAYMENT-REQUIRED"]
    refute_nil encoded
    decoded = Mpp::X402::Header.decode_payment_required(encoded)
    assert_equal URL, decoded["resource"]["url"]
    assert_equal "exact", decoded["accepts"][0]["scheme"]
    assert_equal "eip155:84532", decoded["accepts"][0]["network"]
    assert_equal "10000", decoded["accepts"][0]["amount"]
  end

  def test_x402_accepted_mismatch_returns_challenge
    challenge = @handler.charge(nil, "0.01")
    payload = x402_payload(challenge, accepted_overrides: {"amount" => "1"})
    result = @handler.charge(nil, "0.01", payment_signature: encode_signature(payload), url: URL)

    assert_instance_of Mpp::Challenge, result
  end

  def test_x402_resource_mismatch_returns_challenge
    challenge = @handler.charge(nil, "0.01")
    payload = x402_payload(challenge, resource_url: "https://api.example.com/other")
    result = @handler.charge(nil, "0.01", payment_signature: encode_signature(payload), url: URL)

    assert_instance_of Mpp::Challenge, result
  end

  def test_post_challenge_includes_body_digest
    result = @handler.charge(nil, "0.01", body: '{"ok":true}')

    assert_equal Mpp::BodyDigest.compute('{"ok":true}'), result.digest
  end

  def test_route_binding_required_rejects_unbound_payload
    method = Mpp::Methods::Evm.charge(
      currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
      recipient: RECIPIENT,
      x402: {facilitator: FACILITATOR, route_binding: :required}
    )
    handler = Mpp::Server::MppHandler.new(method: method, realm: REALM, secret_key: SECRET)
    challenge = handler.charge(nil, "0.01", body: '{"query":"paid"}')
    payload = x402_payload(challenge)
    result = handler.charge(
      nil,
      "0.01",
      payment_signature: encode_signature(payload),
      url: URL,
      body: '{"query":"paid"}'
    )

    assert_instance_of Mpp::Challenge, result
  end

  def test_route_binding_required_rejects_unbound_bodyless_payload
    handler = required_binding_handler
    challenge = handler.charge(nil, "0.01")
    assert_nil challenge.digest
    assert_nil challenge.opaque

    stub_facilitator(transaction: "0xsettled")
    result = nil
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      result = handler.charge(
        nil,
        "0.01",
        payment_signature: encode_signature(x402_payload(challenge)),
        url: URL,
        http_method: "GET"
      )
    end

    assert_instance_of Mpp::Challenge, result
    assert_not_requested :post, "#{FACILITATOR}/verify"
  end

  def test_route_binding_required_accepts_route_bound_bodyless_payload
    handler = required_binding_handler
    stub_facilitator(transaction: "0xsettled")
    challenge = handler.charge(nil, "0.01")
    payload = route_bound_payload(challenge, http_method: "GET")

    result = nil
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      result = handler.charge(nil, "0.01", payment_signature: encode_signature(payload), url: URL, http_method: "GET")
    end

    refute_instance_of Mpp::Challenge, result
  end

  def test_route_binding_required_rejects_route_bound_payload_for_other_resource
    handler = required_binding_handler
    challenge = handler.charge(nil, "0.01")
    payload = route_bound_payload(challenge, http_method: "GET", resource_url: "https://api.example.com/other")

    stub_facilitator(transaction: "0xsettled")
    result = nil
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      result = handler.charge(nil, "0.01", payment_signature: encode_signature(payload), url: URL, http_method: "GET")
    end

    assert_instance_of Mpp::Challenge, result
    assert_not_requested :post, "#{FACILITATOR}/verify"
  end

  def test_route_binding_resource_accepts_unbound_bodyless_payload
    stub_facilitator(transaction: "0xsettled")
    challenge = @handler.charge(nil, "0.01")
    payload = x402_payload(challenge).except("resource")

    result = nil
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      result = @handler.charge(nil, "0.01", payment_signature: encode_signature(payload), url: URL, http_method: "GET")
    end

    refute_instance_of Mpp::Challenge, result
  end

  def test_successful_x402_payment_settles_via_facilitator
    stub_facilitator(transaction: "0xsettled")
    challenge = @handler.charge(nil, "0.01")
    payload = x402_payload(challenge)
    signature = encode_signature(payload)

    result = nil
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      result = @handler.charge(nil, "0.01", payment_signature: signature, url: URL)
    end

    refute_instance_of Mpp::Challenge, result
    credential, receipt = result
    assert_equal "evm", receipt.method
    assert_equal "0xsettled", receipt.reference
    assert_instance_of Mpp::Methods::Evm::X402Credential, credential
    refute credential.payload.key?("_x402")

    headers = {}
    @method.decorate_receipt(headers, receipt, credential, payment_signature: signature)
    decoded = Mpp::X402::Header.decode_payment_response(headers["PAYMENT-RESPONSE"])
    assert_equal true, decoded["success"]
    assert_equal "0xsettled", decoded["transaction"]
    assert_equal PAYER, decoded["payer"]
  end

  def test_payment_success_hook_runs_after_x402_settlement
    seen = []
    method = Mpp::Methods::Evm.charge(
      currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
      recipient: RECIPIENT,
      x402: {facilitator: FACILITATOR},
      on_payment_success: ->(payload) { seen << payload }
    )
    handler = Mpp::Server::MppHandler.new(method: method, realm: REALM, secret_key: SECRET)
    stub_facilitator(transaction: "0xsettled")
    challenge = handler.charge(nil, "0.01")

    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      handler.charge(nil, "0.01", payment_signature: encode_signature(x402_payload(challenge)), url: URL)
    end

    assert_equal 1, seen.length
    assert_equal({name: "evm", intent: "charge"}, seen.first[:method])
    assert_equal "0xsettled", seen.first[:receipt].reference
  end

  def test_failed_facilitator_verify_returns_challenge
    stub_request(:post, "#{FACILITATOR}/verify")
      .to_return(status: 200, body: {isValid: false, invalidReason: "insufficient"}.to_json)
    challenge = @handler.charge(nil, "0.01")
    result = nil
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      result = @handler.charge(nil, "0.01", payment_signature: encode_signature(x402_payload(challenge)), url: URL)
    end

    assert_instance_of Mpp::Challenge, result
  end

  def test_native_credential_cannot_forge_x402_marker_to_skip_nonce_binding
    expires = Time.now.utc + 300
    _challenge_a, credential_a = native_credential(@handler.charge(nil, "0.01", expires: expires.iso8601(3)))
    challenge_b = @handler.charge(nil, "0.01", expires: (expires + 1).iso8601(3))
    refute_equal Mpp::Methods::Evm::Authorization.challenge_hash(challenge_b.to_echo), credential_a.payload["nonce"]
    forged = Mpp::Credential.new(
      challenge: challenge_b.to_echo,
      payload: credential_a.payload.merge("_x402" => true)
    )
    stub_facilitator(transaction: "0xsettled")

    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      error = assert_raises(Mpp::VerificationFailedError) do
        @handler.charge(forged.to_authorization, "0.01")
      end
      assert_match(/challenge hash mismatch/, error.message)
    end

    assert_not_requested :post, "#{FACILITATOR}/verify"
    assert_not_requested :post, "#{FACILITATOR}/settle"
  end

  def test_compose_flattens_x402_accepts
    tempo = ComposeLikeMethod.new
    handler = Mpp::Server::MppHandler.new(methods: [tempo, @method], realm: REALM, secret_key: SECRET)
    result = handler.compose(
      [tempo, {amount: "0.01"}],
      [@method, {amount: "0.01"}]
    ).call(url: URL, http_method: "GET")

    encoded = result.extra_headers["PAYMENT-REQUIRED"]
    refute_nil encoded
    decoded = Mpp::X402::Header.decode_payment_required(encoded)
    assert_equal 1, decoded["accepts"].length
    assert_equal "exact", decoded["accepts"][0]["scheme"]
    assert_equal 2, result.challenges.length
  end

  def test_validate_checks_facilitator_without_settling
    challenge, credential = native_credential
    stub_facilitator(transaction: "0xsettled")
    intent = @method.intents.fetch("charge")

    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      2.times do
        validation = intent.validate(credential, challenge.request)
        assert_instance_of Mpp::Validation, validation
        assert_equal "evm", validation.method
        assert_equal "charge", validation.intent
        assert_equal({payer: PAYER}, validation.details)
        assert_same credential, validation.credential
        assert_same challenge.request, validation.request
      end
    end

    assert_requested :post, "#{FACILITATOR}/verify", times: 2
    assert_not_requested :post, "#{FACILITATOR}/settle"
  end

  def test_broadcast_only_settles_like_mppx
    challenge, credential = native_credential
    stub_facilitator(transaction: "0xsettled")
    intent = @method.intents.fetch("charge")

    receipt = intent.broadcast(credential, challenge.request)

    assert_equal "0xsettled", receipt.reference
    assert_equal "evm", receipt.method
    assert_requested :post, "#{FACILITATOR}/settle", times: 1
    assert_not_requested :post, "#{FACILITATOR}/verify"
  end

  def test_deprecated_verify_validates_then_broadcasts
    challenge, credential = native_credential
    calls = []
    stub_request(:post, "#{FACILITATOR}/verify").to_return do
      calls << :validate
      {status: 200, body: {isValid: true}.to_json}
    end
    stub_request(:post, "#{FACILITATOR}/settle").to_return do
      calls << :broadcast
      {status: 200, body: {success: true, transaction: "0xsettled"}.to_json}
    end
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      assert_equal "0xsettled", @method.intents.fetch("charge").verify(credential, challenge.request).reference
    end
    assert_equal [:validate, :broadcast], calls
  end

  def test_signed_authorization_settles
    stub_facilitator(transaction: "0xsettled")

    _credential, receipt = @handler.charge(signed_credential.to_authorization, "0.01")

    assert_equal "0xsettled", receipt.reference
  end

  def test_malformed_signatures_fail_verification
    credential = signed_credential
    signature = credential.payload["signature"]
    [
      "", "0x", signature[0..-2], "#{signature}00", "0x#{"zz" * 65}", "0x\xFF#{"0" * 129}"
    ].each do |malformed|
      assert_raises(Mpp::VerificationFailedError, malformed.inspect) do
        @handler.charge(authorization_with_signature(credential, malformed), "0.01")
      end
    end
    assert_not_requested :post, "#{FACILITATOR}/verify"
  end

  def test_invalid_signature_stops_before_facilitator
    challenge, credential = native_credential
    Mpp::Methods::Evm::Authorization.stub(:recover, nil) do
      assert_raises(Mpp::VerificationFailedError) do
        @method.intents.fetch("charge").verify(credential, challenge.request)
      end
    end
    assert_not_requested :post, "#{FACILITATOR}/verify"
    assert_not_requested :post, "#{FACILITATOR}/settle"
  end

  def test_facilitator_validation_failure_prevents_settlement
    challenge, credential = native_credential
    stub_request(:post, "#{FACILITATOR}/verify")
      .to_return(status: 200, body: {isValid: false, invalidReason: "insufficient funds"}.to_json)
    Mpp::Methods::Evm::Authorization.stub(:recover, PAYER) do
      error = assert_raises(Mpp::VerificationFailedError) do
        @method.intents.fetch("charge").verify(credential, challenge.request)
      end
      assert_match(/insufficient funds/, error.message)
    end
    assert_not_requested :post, "#{FACILITATOR}/settle"
  end

  private

  def native_credential(challenge = @handler.charge(nil, "0.01"))
    auth = x402_payload(challenge).fetch("payload")
    payload = auth.fetch("authorization").merge(
      "type" => "authorization", "signature" => auth.fetch("signature"),
      "nonce" => Mpp::Methods::Evm::Authorization.challenge_hash(challenge.to_echo)
    )
    [challenge, Mpp::Credential.new(challenge: challenge.to_echo, payload: payload)]
  end

  def signed_credential
    account = Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}")
    challenge, credential = native_credential
    payload = credential.payload.merge("from" => account.address)
    hash = Mpp::Methods::Evm::Authorization.signing_hash(
      authorization: @method.authorization, chain_id: @method.chain_id, currency: challenge.request["currency"],
      from: payload["from"], to: payload["to"], value: payload["value"],
      valid_after: payload["validAfter"], valid_before: payload["validBefore"], nonce: payload["nonce"]
    )
    credential.with(payload: payload.merge("signature" => "0x#{account.sign_hash(hash).unpack1("H*")}"))
  end

  # Edits the encoded JSON, because JSON.generate refuses the invalid UTF-8 a client can send.
  def authorization_with_signature(credential, signature)
    json = Base64.urlsafe_decode64(credential.to_authorization.delete_prefix("Payment "))
    "Payment #{Base64.urlsafe_encode64(json.sub(credential.payload["signature"], signature.b))}"
  end

  def requirements_for(challenge)
    Mpp::X402::Server.to_payment_requirements(
      challenge.request,
      authorization: @method.authorization,
      max_timeout_seconds: 300
    )
  end

  def x402_payload(challenge, accepted_overrides: {}, resource_url: URL)
    {
      "accepted" => requirements_for(challenge).merge(accepted_overrides),
      "payload" => {
        "authorization" => {
          "from" => PAYER,
          "nonce" => "0x#{"11" * 32}",
          "to" => RECIPIENT,
          "validAfter" => "0",
          "validBefore" => (Time.now.to_i + 600).to_s,
          "value" => challenge.request["amount"]
        },
        "signature" => "0x#{"22" * 65}"
      },
      "resource" => {"url" => resource_url},
      "x402Version" => 2
    }
  end

  def required_binding_handler
    method = Mpp::Methods::Evm.charge(
      currency: Mpp::Methods::Evm::Assets::BASE_SEPOLIA_USDC,
      recipient: RECIPIENT,
      x402: {facilitator: FACILITATOR, route_binding: :required}
    )
    Mpp::Server::MppHandler.new(method: method, realm: REALM, secret_key: SECRET)
  end

  def route_bound_payload(challenge, http_method:, resource_url: URL)
    payload = x402_payload(challenge, resource_url: resource_url)
    extensions = Mpp::X402::Server.route_extensions(challenge, http_method)
    extensions[Mpp::X402::MPPX_EXTENSION_KEY]["info"]["nonce"] = "client-nonce"
    payload["extensions"] = extensions
    payload["payload"]["authorization"]["nonce"] = Mpp::X402::Server.route_nonce(
      accepted: payload["accepted"],
      resource: payload["resource"],
      extensions: extensions
    )
    payload
  end

  def encode_signature(payload)
    Mpp::X402::Header.encode_payment_signature(payload)
  end

  def stub_facilitator(transaction:)
    stub_request(:post, "#{FACILITATOR}/verify")
      .to_return(status: 200, body: {isValid: true, payer: PAYER}.to_json)
    stub_request(:post, "#{FACILITATOR}/settle")
      .to_return(status: 200, body: {
        success: true,
        transaction: transaction,
        network: "eip155:84532",
        payer: PAYER
      }.to_json)
  end

  class ComposeLikeMethod
    attr_reader :name, :intents, :currency, :recipient, :decimals

    def initialize
      @name = "tempo"
      @currency = Mpp::Methods::Tempo::Defaults::PATH_USD
      @recipient = "0x#{"0" * 39}1"
      @decimals = 6
      @intents = {"charge" => Intent.new}
    end

    class Intent
      def name
        "charge"
      end

      def verify(_credential, _request)
        Mpp::Receipt.success("0xtempo", method: "tempo")
      end
    end
  end
end

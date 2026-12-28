# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class TestAccount < Minitest::Test
  def test_from_key
    account = Mpp::Methods::Tempo::Account.from_key(
      "0x4c0883a69102937d6231471b5dbb6204fe512961708279f01a7f7e1df7a8b9e2"
    )

    assert account.address.start_with?("0x")
    assert_equal 42, account.address.length
  end

  def test_sign_hash
    account = Mpp::Methods::Tempo::Account.from_key(
      "0x4c0883a69102937d6231471b5dbb6204fe512961708279f01a7f7e1df7a8b9e2"
    )
    msg_hash = "\x00" * 32
    sig = account.sign_hash(msg_hash)

    assert_equal 65, sig.bytesize
  end

  def test_sign_hash_rejects_wrong_size
    account = Mpp::Methods::Tempo::Account.from_key(
      "0x4c0883a69102937d6231471b5dbb6204fe512961708279f01a7f7e1df7a8b9e2"
    )
    assert_raises(ArgumentError) { account.sign_hash("\x00" * 16) }
  end

  def test_from_env
    ENV["TEST_TEMPO_KEY"] = "0x4c0883a69102937d6231471b5dbb6204fe512961708279f01a7f7e1df7a8b9e2"
    account = Mpp::Methods::Tempo::Account.from_env("TEST_TEMPO_KEY")

    assert account.address.start_with?("0x")
  ensure
    ENV.delete("TEST_TEMPO_KEY")
  end

  def test_from_key_names_the_missing_gem
    missing = ->(name) { raise LoadError, "cannot load such file -- #{name}" }
    error = Kernel.stub(:require, missing) do
      assert_raises(LoadError) { Mpp::Methods::Tempo::Account.from_key("0x#{"11" * 32}") }
    end

    assert_includes error.message, "gem install rbsecp256k1"
  end

  def test_from_env_raises_when_missing
    ENV.delete("NONEXISTENT_KEY")
    assert_raises(ArgumentError) { Mpp::Methods::Tempo::Account.from_env("NONEXISTENT_KEY") }
  end
end

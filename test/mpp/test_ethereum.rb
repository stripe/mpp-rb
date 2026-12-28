# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class TestEthereum < Minitest::Test
  # web3.js documentation vector: accounts.sign("Some data", key).
  KEY = "0x4c0883a69102937d6231471b5dbb6204fe5129617082792ae468d01a3f362318"
  ADDRESS = "0x2c7536E3605D9C16a7a3D7b1898e529396a65c23"
  HASH = ["1da44b586eb0729ff70a73c326926f6ed5a25f5b056e7f47fbc6e58d86871655"].pack("H*")
  RS = "b91467e570a6466aa9e9876cbcd013baba02900b8979d43fe208a4a4f339f5fd6007e74cd82e037b800186422fc2da167c747ef045e5d18a5f5d4300f8e1a029"

  def test_keccak256_is_not_sha3
    assert_equal "c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470",
      Mpp::Ethereum.keccak256("").unpack1("H*")
  end

  def test_signs_and_recovers_the_web3_vector
    key_pair = Mpp::Ethereum.key_pair(KEY)

    assert_equal ADDRESS, Mpp::Ethereum.public_key_to_address(key_pair.public_key)
    assert_equal "#{RS}1c", Mpp::Ethereum.sign(key_pair, HASH).unpack1("H*")
    assert_equal ADDRESS, Mpp::Ethereum.recover_address(HASH, ["#{RS}1c"].pack("H*"))
    assert_equal ADDRESS, Mpp::Ethereum.recover_address(HASH, ["#{RS}01"].pack("H*"))
  end

  def test_flipped_recovery_id_recovers_another_address
    assert_equal "0x58F4cF0f5122EFf03A7458EC90BB640C23cd40E7",
      Mpp::Ethereum.recover_address(HASH, ["#{RS}1b"].pack("H*"))
  end

  def test_unrecoverable_signatures_return_nil
    order = "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141"
    [
      "", RS, "#{RS}1c00", "#{RS}02", "#{RS}1d", "#{RS}25",
      "#{"00" * 64}1b", "#{order}#{RS[64, 64]}1b", "#{RS[0, 64]}#{order}1b"
    ].each do |hex|
      assert_nil Mpp::Ethereum.recover_address(HASH, [hex].pack("H*")), hex
    end
  end

  def test_recovery_names_the_missing_gem
    missing = ->(name) { raise LoadError, "cannot load such file -- #{name}" }
    error = Kernel.stub(:require, missing) do
      assert_raises(LoadError) { Mpp::Ethereum.recover_address(HASH, ["#{RS}1c"].pack("H*")) }
    end

    assert_includes error.message, "gem install rbsecp256k1"
  end

  def test_key_pair_rejects_malformed_private_keys
    assert_raises(ArgumentError) { Mpp::Ethereum.key_pair("0x1234") }
  end
end

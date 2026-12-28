# typed: false
# frozen_string_literal: true

module Mpp
  module Methods
    module Tempo
      # Signs with a Secp256k1::KeyPair. Requires the `rbsecp256k1` gem.
      class Account
        attr_reader :key

        def initialize(key)
          @key = key
        end

        # Load from hex private key (0x-prefixed).
        def self.from_key(private_key)
          new(Ethereum.key_pair(private_key))
        end

        # Load from environment variable.
        def self.from_env(var = "TEMPO_PRIVATE_KEY")
          key = ENV.fetch(var, nil)
          raise ArgumentError, "$#{var} not set" unless key && !key.empty?

          from_key(key)
        end

        # Get the account's Ethereum address (checksummed).
        def address
          Ethereum.public_key_to_address(@key.public_key)
        end

        # Get the private key as hex string.
        def private_key
          "0x#{@key.private_key.data.unpack1("H*")}"
        end

        # Sign a 32-byte hash, return 65-byte signature (r || s || v).
        def sign_hash(msg_hash)
          raise ArgumentError, "msg_hash must be 32 bytes, got #{msg_hash.bytesize}" unless msg_hash.bytesize == 32

          Ethereum.sign(@key, msg_hash)
        end
      end
    end
  end
end

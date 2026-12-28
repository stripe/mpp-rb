# typed: false
# frozen_string_literal: true

require "digest/keccak"

module Mpp
  # Keccak-256, addresses and recoverable ECDSA signatures, the way Ethereum uses them.
  # Signatures are 65 raw bytes: r || s || v. Everything but the hash needs the
  # optional `rbsecp256k1` gem, a binding to bitcoin-core/secp256k1.
  module Ethereum
    module_function

    # Ethereum Keccak-256. SHA3-256 is not a substitute (different padding).
    def keccak256(data)
      Digest::Keccak.digest(data, 256)
    end

    def checksum_address(address)
      hex = address.to_s.delete_prefix("0x").downcase
      raise ArgumentError, "invalid address: #{address}" unless hex.match?(/\A[a-f0-9]{40}\z/)

      hash = keccak256(hex).unpack1("H*")
      "0x#{hex.each_char.with_index.map { |char, index| (hash[index] >= "8") ? char.upcase : char }.join}"
    end

    # The checksummed address that signed the 32-byte hash, or nil when the
    # signature is malformed or no key can be recovered from it.
    def recover_address(hash, signature)
      require_secp256k1!
      return nil unless signature.bytesize == 65

      v = signature.getbyte(64)
      recovery_id = (v >= 27) ? v - 27 : v
      return nil unless [0, 1].include?(recovery_id)

      begin
        recoverable = context.recoverable_signature_from_compact(signature.byteslice(0, 64), recovery_id)
        public_key = recoverable.recover_public_key(hash)
      rescue ::Secp256k1::Error
        return nil
      end
      public_key_to_address(public_key)
    end

    def public_key_to_address(public_key)
      checksum_address(keccak256(public_key.uncompressed.byteslice(1, 64)).byteslice(12, 20).unpack1("H*"))
    end

    def key_pair(private_key)
      require_secp256k1!
      hex = private_key.delete_prefix("0x")
      raise ArgumentError, "private key must be 32 bytes of hex" unless hex.match?(/\A[a-fA-F0-9]{64}\z/)

      context.key_pair_from_private_key([hex].pack("H*"))
    end

    def sign(key_pair, hash)
      compact, recovery_id = context.sign_recoverable(key_pair.private_key, hash).compact
      compact + [recovery_id + 27].pack("C")
    end

    # Randomized once: blinding protects signing keys against side channels.
    def context
      @context ||= ::Secp256k1::Context.create
    end

    def require_secp256k1!
      Kernel.require "rbsecp256k1"
    rescue LoadError
      raise LoadError, "rbsecp256k1 gem is required for Ethereum signatures. Install with: gem install rbsecp256k1"
    end
  end
end

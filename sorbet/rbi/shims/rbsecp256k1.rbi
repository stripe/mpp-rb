# typed: false

module Secp256k1
  class Error < StandardError; end

  class Context
    def self.create; end
    def key_pair_from_private_key(private_key_data); end
    def recoverable_signature_from_compact(compact_signature, recovery_id); end
    def sign_recoverable(private_key, hash32); end
  end
end

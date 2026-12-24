require "json"
require "openssl"
require "time"

module JobGuard
  class Envelope
    VERSION = 1
    MAX_BYTES = 64 * 1024 * 1024
    MINIMUM_RSA_BITS = 2048
    ALGORITHMS = %w[ed25519 ecdsa-sha256 rsa-sha256].freeze
    FIELDS = %w[format format_version jobguard_version created_at payload digest signature].freeze

    attr_reader :document

    def self.seal(format, payload, now: Time.now)
      body = {
        "format" => format, "format_version" => VERSION, "jobguard_version" => JobGuard::VERSION, "created_at" => now.utc.iso8601, "payload" => payload
      }
      new(body.merge("digest" => Fingerprint.digest(body), "signature" => nil))
    end

    def self.open(path, format)
      document = ReportFile.parse(path)
      raise ReportError, "#{path} is not a #{format} file" unless document.is_a?(Hash) && document["format"] == format
      if document["format_version"] != VERSION
        raise ReportError,
              "#{path} uses format version #{document["format_version"].inspect}; this JobGuard reads #{VERSION}"
      end
      raise ReportError, "#{path} has no payload" unless document["payload"].is_a?(Hash)

      unknown = document.keys - FIELDS
      raise ReportError, "#{path} has unknown fields: #{unknown.first(5).join(", ")}" if unknown.any?

      new(document)
    end

    def self.read_key(path, passphrase: ENV.fetch("JOBGUARD_KEY_PASSPHRASE", ""))
      raise ConfigurationError, "key file #{path} does not exist" unless File.file?(path)

      key = OpenSSL::PKey.read(File.read(path), passphrase)
      algorithm(key)
      key
    rescue OpenSSL::OpenSSLError
      raise ConfigurationError, "#{path} is not a readable PEM key (set JOBGUARD_KEY_PASSPHRASE if it is encrypted)"
    end

    def self.algorithm(key)
      case key
      when OpenSSL::PKey::RSA
        raise ConfigurationError, "RSA keys need at least #{MINIMUM_RSA_BITS} bits" if key.n.num_bits < MINIMUM_RSA_BITS

        "rsa-sha256"
      when OpenSSL::PKey::EC then "ecdsa-sha256"
      else
        raise ConfigurationError, "only Ed25519, ECDSA and RSA keys are supported" unless key.oid.casecmp?("ED25519")

        "ed25519"
      end
    end

    def self.key_id(key)
      der = key.respond_to?(:public_to_der) ? key.public_to_der : key.public_key.to_der
      Digest::SHA256.hexdigest(der)[0, 16]
    end

    def initialize(document)
      @document = document
    end

    def payload
      document["payload"]
    end

    def created_at
      Time.iso8601(document["created_at"].to_s)
    rescue ArgumentError
      nil
    end

    def intact?
      document["digest"] == Fingerprint.digest(document.except("digest", "signature"))
    end

    def signed?
      !document["signature"].nil?
    end

    def sign(key)
      algorithm = self.class.algorithm(key)
      raise ConfigurationError, "signing needs a private key" unless private?(key)

      value = key.sign(algorithm == "ed25519" ? nil : "SHA256", signed_text)
      self.class.new(document.merge("signature" => { "algorithm" => algorithm, "key_id" => self.class.key_id(key), "value" => [value].pack("m0") }))
    end

    def signed_by?(key)
      signature = document["signature"]
      return false unless signature.is_a?(Hash) && signature["algorithm"] == self.class.algorithm(key)

      value = signature["value"].to_s.unpack1("m0")
      if key.verify(signature["algorithm"] == "ed25519" ? nil : "SHA256", value, signed_text)
        true
      else
        false
      end
    rescue ArgumentError, OpenSSL::PKey::PKeyError
      false
    end

    def to_json(*)
      "#{JSON.pretty_generate(document)}\n"
    end

    private

    def private?(key)
      key.respond_to?(:private?) ? key.private? : !key.private_to_der.nil?
    rescue OpenSSL::PKey::PKeyError
      false
    end

    def signed_text
      "#{document["format"]}\n#{document["format_version"]}\n#{document["digest"]}"
    end
  end
end

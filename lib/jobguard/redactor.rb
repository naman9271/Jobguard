module JobGuard
  module Redactor
    MASK = "[REDACTED]".freeze
    MAX_LENGTH = 500

    CONNECTION_URL = %r{\b(rediss?|postgres(?:ql)?|mysql2?|trilogy|amqps?|mongodb(?:\+srv)?|unix)://[^\s"'<>]+}i
    URL_CREDENTIALS = %r{\b([a-z][a-z0-9+.-]*)://[^\s/@"'<>]+@}i
    EMAIL = /[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/i
    BEARER = %r{\b(bearer|basic)\s+[A-Z0-9._~+/=-]{8,}}i
    SECRET_WORD = /password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|authorization|credential/i
    ASSIGNMENT = /\b([A-Z0-9_-]*(?:#{SECRET_WORD})[A-Z0-9_-]*)(["']?\s*(?:=>|=|:)\s*)("[^"]*"|'[^']*'|[^\s,;&}]+)/i
    PROVIDER_KEY = /\b(?:sk|pk|rk|ghp|gho|ghs|xox[abp]|AKIA)[_-]?[A-Za-z0-9_-]{12,}\b/
    JWT = /\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*/
    CARD_CANDIDATE = /\b(?:4|5[1-5]|2[2-7]|3[47]|6)(?:[ -]?\d){11,17}\b/
    SECRET_ENV_NAME = /PASS|SECRET|TOKEN|API_?KEY|PRIVATE|CREDENTIAL|MASTER_KEY|DATABASE_URL|REDIS_URL/i
    MIN_SECRET_LENGTH = 6

    module_function

    def scrub(text, limit: MAX_LENGTH)
      clean = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?")
      environment_secrets.each { |secret| clean = clean.gsub(secret, MASK) }
      clean = clean.gsub(CONNECTION_URL) { "#{Regexp.last_match(1)}://#{MASK}" }
      clean = clean.gsub(URL_CREDENTIALS) { "#{Regexp.last_match(1)}://#{MASK}@" }
      clean = clean.gsub(BEARER) { "#{Regexp.last_match(1)} #{MASK}" }
      clean = clean.gsub(ASSIGNMENT) { "#{Regexp.last_match(1)}#{Regexp.last_match(2)}#{MASK}" }
      clean = clean.gsub(JWT, MASK).gsub(PROVIDER_KEY, MASK).gsub(EMAIL, MASK)
      clean = clean.gsub(CARD_CANDIDATE) { |match| luhn?(match) ? MASK : match }
      clean = clean.gsub(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/, "?")
      clean.length > limit ? "#{clean[0, limit]}… (truncated)" : clean
    end

    def value(object)
      case object
      when nil, true, false, Integer then object
      when Float then object.finite? ? object : object.to_s
      when String then scrub(object, limit: 200)
      when Symbol then scrub(object.to_s, limit: 200)
      when Array then "#{MASK} Array(#{object.size})"
      when Hash then "#{MASK} Hash(#{object.size})"
      when Time then object.getutc.iso8601(6)
      else
        numeric?(object) ? object.to_s : "#{MASK} #{object.class.name || "anonymous"}"
      end
    end

    def deep(object, limit: MAX_LENGTH)
      case object
      when Hash then object.to_h { |key, item| [key.to_s, deep(item, limit: limit)] }
      when Array then object.map { |item| deep(item, limit: limit) }
      when String then scrub(object, limit: limit)
      when Symbol then scrub(object.to_s, limit: limit)
      when Float then object.finite? ? object : object.to_s
      when nil, true, false, Integer then object
      else value(object)
      end
    end

    def error(exception)
      { "class" => exception.class.name.to_s, "message" => scrub(exception.message.to_s) }
    end

    def environment_secrets
      ENV.filter_map { |name, secret| secret if name.match?(SECRET_ENV_NAME) && secret.length >= MIN_SECRET_LENGTH }
         .uniq
         .sort_by { |secret| -secret.length }
    end

    def numeric?(object)
      object.is_a?(Numeric)
    end

    def luhn?(candidate)
      digits = candidate.delete("^0-9").chars.map(&:to_i)
      return false unless digits.size.between?(13, 19)

      sum = digits.reverse.each_with_index.sum do |digit, index|
        next digit if index.even?

        doubled = digit * 2
        doubled > 9 ? doubled - 9 : doubled
      end
      (sum % 10).zero?
    end
  end
end

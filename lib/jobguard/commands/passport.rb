module JobGuard
  module Commands
    class Passport < Base
      takes "create|inspect|verify"

      private

      def add_options(options)
        add_report_option(options)
        options.on("--sign-key PATH", "PEM private key to sign with (create)") { |value| @options[:sign_key] = value }
        options.on("--public-key PATH", "PEM public key the signature has to match (verify)") { |value| @options[:public_key] = value }
        options.on("--max-age DAYS", Integer, "Oldest acceptable result (verify, default: 30)") { |value| @options[:max_age] = value }
      end

      def run(argv)
        action = argv.shift
        usage!("passport needs create, inspect or verify") unless %w[create inspect verify].include?(action)
        { "create" => :create, "inspect" => :describe, "verify" => :verify }.fetch(action).then { |name| send(name, argv) }
      end

      def create(argv)
        no_more!(argv)
        passport = JobGuard::Passport.create(report_results)
        passport = passport.sign(Envelope.read_key(@options[:sign_key])) if @options[:sign_key]
        deliver(passport.envelope.to_json)
        0
      end

      def read(argv)
        path = argv.shift || usage!("pass a passport file")
        no_more!(argv)
        JobGuard::Passport.read(path)
      end

      def describe(argv)
        passport = read(argv)
        deliver(@options[:format] == "json" ? json(passport.envelope.payload.except("results")) : passport.to_text)
        0
      end

      def verify(argv)
        passport = read(argv)
        key = Envelope.read_key(@options[:public_key]) if @options[:public_key]
        checks = passport.verify(key: key, max_age_days: @options[:max_age] || 30)
        code = JobGuard::Passport.exit_code(checks)
        document = { "schema_version" => 1, "exit_code" => code, "checks" => checks.map(&:to_h) }
        text = checks.map { |check| "  #{check.state.to_s.ljust(10)} #{check.name}: #{Redactor.scrub(check.message)}" }.join("\n")
        deliver(if @options[:format] == "json"
                  json(document)
                else
                  "#{text}\n#{JobGuard::Passport.verdict(checks)}\n"
                end)
        code
      end
    end
  end
end

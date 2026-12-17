module Settings
  module SheerId

    # Not a secret, and not admin-editable: this id ships inside the iframe URL
    # that every visitor's browser loads, so it belongs in the repo where it is
    # reviewable. Override per environment to point at a different program.
    #
    # This default is a development/test program, so the live site refuses to fall
    # back to it: a deploy without `SHEERID_PROGRAM_ID` would otherwise send real
    # educators through test verification. QA and staging may use it.
    DEFAULT_PROGRAM_ID = '6a7c5eb82050c35ab0e1f676'.freeze

    # A program verification URL is the one that speaks the iframe protocol our
    # `newflow/sheerid_iframe.js` listens to. A hosted offers.sheerid.com page
    # renders the same form but never reports its height, which is what left the
    # frame stuck at a hardcoded size.
    ORIGIN = 'https://services.sheerid.com'.freeze

    class << self

      def program_id
        configured = ENV['SHEERID_PROGRAM_ID'].presence
        return configured if configured
        raise 'SHEERID_PROGRAM_ID must be set on the live site' if live_site?

        DEFAULT_PROGRAM_ID
      end

      def origin
        ORIGIN
      end

      def verification_url
        "#{origin}/verify/#{program_id}/"
      end

      private

      # Names bit-deployment treats as the live environment.
      LIVE_ENVIRONMENT_NAMES = [nil, 'production', 'prod'].freeze

      # QA and staging also run with RAILS_ENV=production, so the environment name
      # tells them apart. A production deploy with no name counts as live.
      def live_site?
        Rails.env.production? &&
          LIVE_ENVIRONMENT_NAMES.include?(Rails.application.secrets.environment_name.presence)
      end

    end

  end
end

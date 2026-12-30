require 'rails_helper'

describe 'device ID tracking', type: :request, api: true, version: :v1 do
  let(:uuid_regex) { /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/ }

  let!(:user) do
    FactoryBot.create :user_with_emails,
                       first_name: 'Bob',
                       last_name: 'Michaels'
  end

  let!(:user_token) do
    FactoryBot.create :doorkeeper_access_token,
                       application: FactoryBot.create(:doorkeeper_application),
                       resource_owner_id: user.id
  end

  {
    "without a consent cookie" => nil,
    "with analytics consent" => 'consentid:abc,consent:yes,action:yes,necessary:yes,analytics:yes',
    "with analytics declined" => 'consentid:abc,consent:no,action:yes,necessary:yes,analytics:no'
  }.each do |description, consent_cookie|
    context description do
      before { cookies['cookieyes-consent'] = consent_cookie if consent_cookie }

      it "sets the device ID cookie" do
        api_get "/api/user"
        expect(response.cookies["oxdid"]).to match(uuid_regex)
      end

      it "sets the cookie when logged in" do
        api_get "/api/user", user_token
        expect(response.cookies["oxdid"]).to match(uuid_regex)
      end

      it "leaves a valid existing ID alone" do
        cookies["oxdid"] = SecureRandom.uuid
        api_get "/api/user"
        expect(response.headers['Set-Cookie'].to_s).not_to include('oxdid=')
      end

      it "replaces an invalid ID" do
        cookies["oxdid"] = "foo"
        api_get "/api/user"
        expect(response.cookies["oxdid"]).to match(uuid_regex)
      end
    end
  end

  it "replaces an ID with extra content on another line" do
    cookies["oxdid"] = "#{SecureRandom.uuid}\nfoo"
    api_get "/api/user"
    expect(response.cookies["oxdid"]).to match(uuid_regex)
  end

  it "expires the cookie after 13 months" do
    api_get "/api/user"
    header = Array(response.headers['Set-Cookie']).join("\n").lines.find { |c| c.start_with?('oxdid=') }
    expires = Time.httpdate(header[/expires=([^;]+)/i, 1])
    expect(expires).to be_within(1.day).of(13.months.from_now)
  end
end

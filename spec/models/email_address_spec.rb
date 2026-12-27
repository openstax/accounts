require 'rails_helper'

describe EmailAddress, type: :model do
  # format validation specs in `email_address_validations_spec.rb`
  # email address provider validation specs in `domain_mx_validator_spec.rb`

  let(:invalid_provider) { "#{SecureRandom.hex(3)}.#{SecureRandom.hex(3)}" }

  let(:strategy) { double('validator') }

  before(:each) do
    EmailDomainMxValidator.strategy = strategy
  end

  describe 'when email provider is whitelisted' do
    it 'does not call the strategy' do
      whitelisted_provider = EmailAddress::WHITELIST.sample
      expect(strategy).to receive(:check).exactly(0).times

      email = EmailAddress.new
      email.user = FactoryBot.create(:user)
      email.value = "WHATEVER@#{whitelisted_provider}"
      email.valid?
    end
  end

  describe 'when not whitelisted nor blacklisted' do
    it 'delegates responsibility of email provider validation' do
      expect(strategy).to receive(:check).with(invalid_provider)

      email = EmailAddress.new
      email.user = FactoryBot.create(:user)
      email.value = "WHATEVER@#{invalid_provider}"
      email.valid?
    end
  end

  describe 'when not valid email provider' do
    before do
      expect(strategy).to receive(:check).with(invalid_provider).and_return(false)
    end

    it 'adds an error missing_mx_records' do
      email = EmailAddress.new
      email.user = FactoryBot.create(:user)
      email.value = "WHATEVER@#{invalid_provider}"
      email.valid?
      expect(email).to have_error(:value, :missing_mx_records)
    end

    it 'blacklists domain in the database' do
      email = EmailAddress.new
      email.user = FactoryBot.create(:user)
      email.value = "WHATEVER@#{invalid_provider}"

      expect{
        email.valid?
      }.to change {
        EmailDomain.where(value: invalid_provider, has_mx: false).count
      }
    end
  end

  describe 'when valid email provider' do
    let(:provider) { 'anyValidEmailProvider123.com' }

    before(:each) do
      expect(strategy).to receive(:check).with(provider).and_return(true)
    end

    it 'whitelists email provider in the database' do
      email = EmailAddress.new
      email.user = FactoryBot.create(:user)
      email.value = "WHATEVER@#{provider}"

      expect{
        email.valid?
      }.to change {
        EmailDomain.where(value: provider, has_mx: true).count
      }
    end
  end

  describe 'invisible and control characters' do
    let(:user) { FactoryBot.create(:user) }
    let(:message) { 'An email address should not contain invisible or control characters' }

    def email_for(value)
      EmailAddress.new(user: user, value: value).tap(&:valid?)
    end

    [
      ["zero-width space", "jo\u200Bhn@gmail.com"],
      ["soft hyphen", "john\u00ADsmith@gmail.com"],
      ["tab", "jo\thn@gmail.com"],
      ["right-to-left mark", "john@gmail.com\u200F"],
      ["trailing bidi marks", "john@gmail.com\u202C\u200F"],
      ["left-to-right isolate", "\u2066john@gmail.com"]
    ].each do |name, value|
      it "rejects a #{name}" do
        expect(email_for(value).errors[:value]).to include(message)
      end
    end

    it 'accepts a plain address' do
      expect(email_for('john@gmail.com').errors[:value]).to be_empty
    end
  end

  describe 'an address saved before a rule existed' do
    let(:email) { FactoryBot.create(:email_address, value: 'john@gmail.com') }

    before do
      email.update_column(:value, "john@gmail.com\u200F")
    end

    # The domain is not whitelisted, so the strategy double would raise if the
    # MX check ran.
    it 'still saves when another field changes' do
      email.reload.verified = true

      expect(email.save).to be(true)
    end

    it 'is checked again when the address itself changes' do
      email.reload.value = "jo\u200Bhn@gmail.com"

      expect(email.save).to be(false)
      expect(email.errors[:value]).to include(
        'An email address should not contain invisible or control characters'
      )
    end
  end

  describe '.claimed?' do
    let(:value) { 'dominic@gmail.com' }

    it 'is false when nobody holds the address' do
      expect(EmailAddress.claimed?(value)).to be false
    end

    it 'is true for an unverified address, case-insensitively' do
      FactoryBot.create(:email_address, value: value)

      expect(EmailAddress.claimed?(value.upcase)).to be true
    end

    it 'skips the excluded user, so retyping your own address is allowed' do
      email = FactoryBot.create(:email_address, value: value)

      expect(EmailAddress.claimed?(value, excluding_user_id: email.user_id)).to be false
      expect(EmailAddress.claimed?(value, excluding_user_id: email.user_id + 1)).to be true
    end
  end
end

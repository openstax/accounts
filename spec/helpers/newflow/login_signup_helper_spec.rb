require 'rails_helper'

module Newflow
  describe LoginSignupHelper, type: :helper do
    describe "#extract_params" do
      context 'happy path' do
        subject { helper.extract_params(url) }
        let(:url) { 'https://openstax.org/?param1=val1&param2=val2' }

        it 'returns the params from a given url as a hash' do
          expect(subject).to match({ param1: 'val1', param2: 'val2'})
        end
      end

      context 'when url has no params' do
        subject { helper.extract_params(url) }
        let(:url) { 'https://openstax.org/?' }

        it 'returns empty hash' do
          expect(subject).to  match({})
        end
      end

      context 'when url is empty string' do
        subject { helper.extract_params(url) }
        let(:url) { '' }

        it 'returns empty hash' do
          expect(subject).to match({})
        end
      end

      context 'when url is nil' do
        subject { helper.extract_params(url) }
        let(:url) { nil }

        it 'returns empty hash' do
          expect(subject).to match({})
        end
      end

      context 'when url is invalid' do
        subject { helper.extract_params(url) }
        let(:url) { 'gibberish.' }

        it 'returns empty hash' do
          expect(subject).to match({})
        end
      end
    end

    describe '#generate_sheer_id_url' do
      subject(:query) { Addressable::URI.parse(helper.generate_sheer_id_url(iframe_uid: 'uid-1')).query_values }

      before do
        controller.request.path = '/i/signup/educator/apply'
        controller.request.env['QUERY_STRING'] = 'r=https://openstax.org&sp=signed&client_id=7'
      end

      it 'asks the form to report its height to this iframe' do
        expect(query).to include('installType' => 'cdn_inline_iframe', 'verificationIframeUid' => 'uid-1')
      end

      it "sends the page's address without its query string" do
        expect(helper.request.fullpath).to include 'sp=signed'
        expect(query['installPageUrl']).to eq 'http://test.host/i/signup/educator/apply'
        expect(query.keys).to contain_exactly('installType', 'installPageUrl', 'verificationIframeUid')
      end
    end

    describe '#sheerid_prefill_email' do
      let(:user) { FactoryBot.create(:user) }

      it 'returns the verified address even when an unverified one came first' do
        FactoryBot.create(:email_address, user: user, value: 'first@example.com', verified: false)
        FactoryBot.create(:email_address, user: user, value: 'verified@example.com', verified: true)

        expect(helper.sheerid_prefill_email(user)).to eq 'verified@example.com'
      end

      it 'returns nil when no address is verified' do
        FactoryBot.create(:email_address, user: user, value: 'first@example.com', verified: false)

        expect(helper.sheerid_prefill_email(user)).to be_nil
      end
    end
  end
end

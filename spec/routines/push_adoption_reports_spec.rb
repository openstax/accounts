require 'rails_helper'

RSpec.describe PushAdoptionReports do
  let(:url) { "#{SfapiHelpers::SFAPI_BASE}/adoptions" }
  let(:accepted) { { status: 202, body: { status: 'accepted', record_type: 'contact', record_id: '003A' }.to_json } }

  def create_user(**attrs)
    FactoryBot.create(:user, :terms_agreed, role: 'instructor', **attrs)
  end

  def create_report(user, overrides = {})
    AdoptionReport.create!({
      user: user,
      book_title: 'Biology 2e',
      salesforce_book_name: 'Biology',
      school_year: '2026 - 27',
      status: 'using',
      source: 'books_modal',
      how_using: AdoptionReport::HOW_USING_OPTIONS.first,
      surface: 'books',
      students: 40
    }.merge(overrides))
  end

  def sent_body
    body = nil
    expect(WebMock).to have_requested(:post, url).with { |req| body = JSON.parse(req.body) }
    body
  end

  before do
    stub_sentry
    allow(Settings::Salesforce).to receive(:push_adoption_reports_enabled).and_return(true)
  end

  it 'does nothing when the kill switch is off' do
    allow(Settings::Salesforce).to receive(:push_adoption_reports_enabled).and_return(false)
    user = create_user(salesforce_contact_id: '003A')
    report = create_report(user)

    described_class.call(user: user)

    expect(WebMock).not_to have_requested(:post, url)
    expect(report.reload.salesforce_pushed_at).to be_nil
  end

  context 'with a Contact' do
    let(:user) { create_user(salesforce_contact_id: '003A') }

    before { stub_request(:post, url).to_return(accepted) }

    it 'sends the report, marks it pushed and logs it' do
      report = create_report(user)

      expect { described_class.call(user: user) }
        .to change { SecurityLog.where(user: user, event_type: SecurityLog.event_types[:adoption_reports_pushed_to_salesforce]).count }.by(1)

      expect(report.reload.salesforce_pushed_at).to be_present
      expect(sent_body).to include('accounts_uuid' => user.uuid, 'contact_id' => '003A', 'lead_id' => nil)
    end

    it 'authenticates with the bearer key' do
      create_report(user)

      described_class.call(user: user)

      expect(WebMock).to have_requested(:post, url).with(headers: { 'Authorization' => 'Bearer sfapi_test_key' })
    end

    it 'sends one request with every unpushed report: abbreviation as is, integer base year, how_using' do
      create_report(user)
      create_report(user, book_title: 'Calculus Volume 1', salesforce_book_name: 'Calculus Volume 1',
                          school_year: '2025 - 26', students: nil, how_using: AdoptionReport::HOW_USING_OPTIONS.last)

      described_class.call(user: user)

      expect(sent_body['books']).to contain_exactly(
        { 'name' => 'Biology', 'students' => 40, 'how_using' => AdoptionReport::HOW_USING_OPTIONS.first, 'base_year' => 2026 },
        { 'name' => 'Calculus Volume 1', 'students' => nil, 'how_using' => AdoptionReport::HOW_USING_OPTIONS.last, 'base_year' => 2025 }
      )
    end

    it 'never sends considering or just looking answers, and sends nothing when they are all there is' do
      considering = create_report(user, status: 'considering', source: 'books_status')
      browsing = create_report(user, status: 'browsing', source: 'books_status', book_title: 'Calculus Volume 1',
                                     salesforce_book_name: 'Calculus Volume 1')

      described_class.call(user: user)
      described_class.call_for_all_unpushed

      expect(WebMock).not_to have_requested(:post, url)
      expect([considering, browsing].map { |report| report.reload.salesforce_pushed_at }).to all(be_nil)
    end

    it 'sends only the using report when a considering answer sits beside it' do
      create_report(user)
      create_report(user, status: 'considering', source: 'books_status', book_title: 'Calculus Volume 1',
                          salesforce_book_name: 'Calculus Volume 1')

      described_class.call(user: user)

      expect(sent_body['books'].map { |book| book['name'] }).to eq(['Biology'])
    end

    it 'passes a [Spanish] suffix through for sfapi to split' do
      create_report(user, book_title: 'Biología 2e', salesforce_book_name: 'Biology [Spanish]')

      described_class.call(user: user)

      expect(sent_body['books'].first['name']).to eq('Biology [Spanish]')
    end

    it 'tags the origin with the surface the report was made on' do
      create_report(user, surface: 'impact')

      described_class.call(user: user)

      expect(sent_body['tracking_parameters'])
        .to eq("#{Rails.application.secrets.openstax_url}/accounts/i/account/impact?related=MyOpenStax")
    end

    it 'sends a complete check-in report' do
      checkin = create_report(user, source: 'check_in', surface: 'check_in')

      described_class.call(user: user)

      expect(checkin.reload.salesforce_pushed_at).to be_present
    end

    it 'does not send incomplete check-in reports, not-using reports or reports without a Salesforce book name' do
      no_use = create_report(user, source: 'check_in', surface: 'check_in', how_using: nil)
      not_using = create_report(user, book_title: 'Chem', salesforce_book_name: 'Chem', status: 'not_using',
                                      source: 'check_in', surface: 'check_in')
      legacy = create_report(user, book_title: 'Old Title', salesforce_book_name: nil, how_using: nil, surface: nil)

      described_class.call(user: user)

      expect(WebMock).not_to have_requested(:post, url)
      expect([no_use, not_using, legacy].map { |r| r.reload.salesforce_pushed_at }).to all(be_nil)
    end

    it 'keeps the stored Contact id when sfapi names the same one' do
      create_report(user)

      described_class.call(user: user)

      expect(user.reload.salesforce_contact_id).to eq('003A')
    end

    it 'replaces a different stored Contact id with the one sfapi names' do
      user.update_column(:salesforce_contact_id, '003OLD')
      create_report(user)

      described_class.call(user: user)

      expect(user.reload.salesforce_contact_id).to eq('003A')
    end
  end

  context 'with only a Lead' do
    let(:user) { create_user(salesforce_lead_id: '00QA') }

    it 'sends the lead id and stores the Contact id when sfapi followed the lead to one' do
      stub_request(:post, url).to_return(accepted)
      report = create_report(user)

      described_class.call(user: user)

      expect(sent_body).to include('contact_id' => nil, 'lead_id' => '00QA')
      expect(user.reload.salesforce_contact_id).to eq('003A')
      expect(report.reload.salesforce_pushed_at).to be_present
    end

    it 'does not store a Lead id as a Contact id' do
      stub_request(:post, url).to_return(status: 202, body: { status: 'accepted', record_type: 'lead', record_id: '00QA' }.to_json)
      report = create_report(user)

      described_class.call(user: user)

      expect(user.reload.salesforce_contact_id).to be_nil
      expect(report.reload.salesforce_pushed_at).to be_present
    end
  end

  context 'when sfapi has no record for the user' do
    let(:user) { create_user }
    let(:not_found) { { status: 404, body: { code: 404, detail: 'none' }.to_json } }

    before { allow(Settings::Salesforce).to receive(:push_leads_enabled).and_return(true) }

    it 'creates the lead once, then sends again' do
      stub_request(:post, url).to_return(not_found).then.to_return(accepted)
      report = create_report(user)
      allow(Newflow::CreateOrUpdateSalesforceLead).to receive(:call) { |user:| user.update!(salesforce_lead_id: '00QNEW') }

      described_class.call(user: user)

      expect(Newflow::CreateOrUpdateSalesforceLead).to have_received(:call).once.with(user: user)
      expect(WebMock).to have_requested(:post, url).twice
      expect(report.reload.salesforce_pushed_at).to be_present
    end

    it 'gives up after one retry when sfapi still finds nothing' do
      stub_request(:post, url).to_return(not_found)
      report = create_report(user)
      allow(Newflow::CreateOrUpdateSalesforceLead).to receive(:call) { |user:| user.update!(salesforce_lead_id: '00QNEW') }

      described_class.call(user: user)

      expect(WebMock).to have_requested(:post, url).twice
      expect(Newflow::CreateOrUpdateSalesforceLead).to have_received(:call).once
      expect(report.reload.salesforce_pushed_at).to be_nil
    end

    it 'leaves the reports unpushed when no lead could be created' do
      stub_request(:post, url).to_return(not_found)
      report = create_report(user)
      allow(Newflow::CreateOrUpdateSalesforceLead).to receive(:call)

      described_class.call(user: user)

      expect(WebMock).to have_requested(:post, url).once
      expect(report.reload.salesforce_pushed_at).to be_nil
    end

    it 'does not create a lead while lead pushes are switched off' do
      allow(Settings::Salesforce).to receive(:push_leads_enabled).and_return(false)
      stub_request(:post, url).to_return(not_found)
      report = create_report(user)
      allow(Newflow::CreateOrUpdateSalesforceLead).to receive(:call)

      described_class.call(user: user)

      expect(Newflow::CreateOrUpdateSalesforceLead).not_to have_received(:call)
      expect(report.reload.salesforce_pushed_at).to be_nil
    end
  end

  context 'when sfapi refuses or fails' do
    let(:user) { create_user(salesforce_contact_id: '003A') }
    let!(:report) { create_report(user) }

    it 'leaves reports unsent on a conflict, without reporting it' do
      stub_request(:post, url).to_return(status: 409, body: { code: 409, detail: 'busy' }.to_json)

      described_class.call(user: user)

      expect(report.reload.salesforce_pushed_at).to be_nil
      expect(Sentry).not_to have_received(:capture_message)
      expect(Sentry).not_to have_received(:capture_exception)
    end

    it 'reports invalid input to Sentry with only ids and counts' do
      stub_request(:post, url).to_return(status: 422, body: { code: 422, detail: "bad #{user.uuid}" }.to_json)

      described_class.call(user: user)

      expect(report.reload.salesforce_pushed_at).to be_nil
      expect(Sentry).to have_received(:capture_message)
        .with(anything, hash_including(extra: { user_id: user.id, report_count: 1 }))
    end

    it 'leaves reports unsent on a 502 and keeps going' do
      stub_request(:post, url).to_return(status: 502, body: '{"code":502,"detail":"x"}')

      expect(described_class.call(user: user).outputs.pushed_user_count).to eq(0)
      expect(report.reload.salesforce_pushed_at).to be_nil
    end

    it 'leaves reports unsent on a timeout' do
      stub_request(:post, url).to_timeout

      described_class.call(user: user)

      expect(report.reload.salesforce_pushed_at).to be_nil
    end
  end

  describe 'sweeping all users' do
    it "keeps going when one user's push fails" do
      bad = create_user(salesforce_contact_id: '003BAD')
      good = create_user(salesforce_contact_id: '003GOOD')
      bad_report = create_report(bad)
      good_report = create_report(good)
      stub_request(:post, url).with { |req| JSON.parse(req.body)['accounts_uuid'] == bad.uuid }
                              .to_return(status: 502, body: '{}')
      stub_request(:post, url).with { |req| JSON.parse(req.body)['accounts_uuid'] == good.uuid }
                              .to_return(status: 202, body: { record_type: 'contact', record_id: '003GOOD' }.to_json)

      described_class.call_for_all_unpushed

      expect(bad_report.reload.salesforce_pushed_at).to be_nil
      expect(good_report.reload.salesforce_pushed_at).to be_present
    end

    it 'reports an outage to Sentry once, not once per user' do
      2.times { create_report(create_user(salesforce_contact_id: "003#{SecureRandom.hex(4)}")) }
      stub_request(:post, url).to_return(status: 502, body: '{}')

      described_class.call_for_all_unpushed

      expect(Sentry).to have_received(:capture_message).once
    end
  end

  context 'with a report held for review' do
    let(:user) { create_user(salesforce_contact_id: '003A') }

    before { stub_request(:post, url).to_return(accepted) }

    it 'sends the normal report beside it and leaves the held one unpushed' do
      normal = create_report(user, book_title: 'Biology 2e', salesforce_book_name: 'Biology', students: 40)
      held = create_report(user, book_title: 'Physics', salesforce_book_name: 'Physics', students: 4000)
      expect(held.review_status).to eq 'needs_review'

      described_class.call(user: user)

      expect(sent_body['books'].map { |book| book['name'] }).to eq ['Biology']
      expect(normal.reload.salesforce_pushed_at).to be_present
      expect(held.reload.salesforce_pushed_at).to be_nil
    end

    it 'sends nothing when every report is held' do
      create_report(user, students: 4000)

      described_class.call(user: user)

      expect(WebMock).not_to have_requested(:post, url)
    end

    it 'sends a held report once a reviewer approves it' do
      held = create_report(user, students: 4000)
      held.update!(review_status: 'approved', reviewed_at: Time.current)

      described_class.call(user: user)

      expect(sent_body['books'].first['students']).to eq 4000
      expect(held.reload.salesforce_pushed_at).to be_present
    end
  end
end

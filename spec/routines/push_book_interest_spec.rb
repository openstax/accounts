require 'rails_helper'

RSpec.describe PushBookInterest do
  let(:url) { "#{SfapiHelpers::SFAPI_BASE}/book-interests" }
  let(:tracking_url) { "#{Rails.application.secrets.openstax_url}/accounts/i/account/books?related=MyOpenStax" }

  def create_user(**attrs)
    FactoryBot.create(:user, :terms_agreed, role: 'instructor', **attrs)
  end

  def create_report(user, overrides = {})
    AdoptionReport.create!({
      user: user,
      book_title: 'Biology 2e',
      salesforce_book_name: 'Biology',
      school_year: '2026 - 27',
      status: 'considering',
      source: 'books_status',
      surface: 'books'
    }.merge(overrides))
  end

  def stub_interest(subject_interest:, refused: [], record_type: 'contact', record_id: '003A')
    stub_request(:post, url).to_return(
      status: 200,
      body: { record_type: record_type, record_id: record_id, subject_interest: subject_interest, refused: refused }.to_json
    )
  end

  def sent_body
    body = nil
    expect(WebMock).to have_requested(:post, url).with { |req| body = JSON.parse(req.body) }
    body
  end

  before do
    stub_sentry
    allow(Settings::Salesforce).to receive(:push_book_interest_enabled).and_return(true)
  end

  it 'does nothing when the kill switch is off' do
    allow(Settings::Salesforce).to receive(:push_book_interest_enabled).and_return(false)
    user = create_user(salesforce_contact_id: '003A')
    report = create_report(user)

    described_class.call(user: user)

    expect(WebMock).not_to have_requested(:post, url)
    expect(report.reload.salesforce_pushed_at).to be_nil
  end

  context 'with a Contact' do
    let(:user) { create_user(salesforce_contact_id: '003A') }

    it 'sends the book to add, tags the source and stamps the row' do
      stub_interest(subject_interest: ['Biology'])
      report = create_report(user)

      described_class.call(user: user)

      expect(sent_body).to include('accounts_uuid' => user.uuid, 'contact_id' => '003A', 'lead_id' => nil,
                                   'add' => ['Biology'], 'remove' => [], 'tracking_parameters' => tracking_url)
      expect(WebMock).to have_requested(:post, url).with(headers: { 'Authorization' => 'Bearer sfapi_test_key' })
      expect(report.reload.salesforce_pushed_at).to be_present
    end

    it 'sends every unsent considering book in one request' do
      stub_interest(subject_interest: %w[Biology Psychology])
      create_report(user)
      create_report(user, book_title: 'Psychology 2e', salesforce_book_name: 'Psychology')

      described_class.call(user: user)

      expect(sent_body['add']).to eq(%w[Biology Psychology])
      expect(WebMock).to have_requested(:post, url).once
    end

    it 'skips rows that are sent, not considering, or have no catalog name' do
      create_report(user, salesforce_pushed_at: 1.day.ago)
      create_report(user, book_title: 'Psychology 2e', salesforce_book_name: 'Psychology', status: 'browsing')
      create_report(user, book_title: 'Mystery', salesforce_book_name: nil)

      described_class.call(user: user)

      expect(WebMock).not_to have_requested(:post, url)
    end

    it 'mirrors the list sfapi returns into which_books, other sources included' do
      stub_interest(subject_interest: %w[Astronomy Biology Psychology])

      described_class.call(user: user, add: ['Psychology'])

      expect(user.reload.which_books).to eq('Astronomy;Biology;Psychology')
    end

    it 'stamps the row but does not stamp a book sfapi refused, and reports the refusal' do
      stub_interest(subject_interest: ['Biology'], refused: ['Bogus'])
      kept = create_report(user)
      refused = create_report(user, book_title: 'Bogus', salesforce_book_name: 'Bogus')

      described_class.call(user: user)

      expect(kept.reload.salesforce_pushed_at).to be_present
      expect(refused.reload.salesforce_pushed_at).to be_nil
      expect(user.reload.which_books).to eq('Biology')
      expect(Sentry).to have_received(:capture_message)
        .with(/refused/, hash_including(extra: hash_including(refused: ['Bogus'])))
    end

    it 'stores a Contact id that differs from the one sfapi names' do
      stub_interest(subject_interest: ['Biology'], record_id: '003NEW')
      create_report(user)

      described_class.call(user: user)

      expect(user.reload.salesforce_contact_id).to eq('003NEW')
    end

    it 'empties which_books when the last book is removed' do
      user.update_column(:which_books, 'Biology')
      stub_interest(subject_interest: [])

      described_class.call(user: user, remove: ['Biology'])

      expect(sent_body).to include('add' => [], 'remove' => ['Biology'])
      expect(user.reload.which_books).to be_nil
    end

    it 'sends a removed book as a removal, not an add, when its considering answer is still unsent' do
      stub_interest(subject_interest: ['Astronomy'])
      report = create_report(user)

      described_class.call(user: user, remove: ['Biology'])

      expect(sent_body).to include('add' => [], 'remove' => ['Biology'])
      expect(report.reload.salesforce_pushed_at).to be_present
    end

    it 'leaves the row unsent and which_books alone on a 502' do
      stub_request(:post, url).to_return(status: 502, body: '{}')
      user.update_column(:which_books, 'Astronomy')
      report = create_report(user)

      expect { described_class.call(user: user) }.not_to raise_error

      expect(report.reload.salesforce_pushed_at).to be_nil
      expect(user.reload.which_books).to eq('Astronomy')
    end

    it 'leaves the row unsent on a conflict' do
      stub_request(:post, url).to_return(status: 409, body: '{}')
      report = create_report(user)

      described_class.call(user: user)

      expect(report.reload.salesforce_pushed_at).to be_nil
      expect(Sentry).not_to have_received(:capture_message)
    end

    it 'reports invalid input to Sentry with only the user id' do
      stub_request(:post, url).to_return(status: 422, body: '{}')
      report = create_report(user)

      described_class.call(user: user)

      expect(report.reload.salesforce_pushed_at).to be_nil
      expect(Sentry).to have_received(:capture_message).with(anything, hash_including(extra: { user_id: user.id }))
    end

    it 'reports an unexpected error to Sentry without raising' do
      allow(Sfapi::Client).to receive(:new).and_raise(RuntimeError, 'boom')
      report = create_report(user)

      expect { described_class.call(user: user) }.not_to raise_error

      expect(report.reload.salesforce_pushed_at).to be_nil
      expect(Sentry).to have_received(:capture_exception)
    end
  end

  context 'with a Lead' do
    it 'sends the lead id' do
      user = create_user(salesforce_lead_id: '00QA')
      stub_interest(subject_interest: ['Biology'], record_type: 'lead', record_id: '00QA')
      report = create_report(user)

      described_class.call(user: user)

      expect(sent_body).to include('contact_id' => nil, 'lead_id' => '00QA')
      expect(user.reload.salesforce_contact_id).to be_nil
      expect(report.reload.salesforce_pushed_at).to be_present
    end
  end

  context 'when sfapi has no Salesforce record for the user' do
    before { stub_request(:post, url).to_return(status: 404, body: '{"code":404,"detail":"none"}') }

    it 'creates nothing and leaves the row unsent for a later run' do
      user = create_user
      report = create_report(user)
      expect(Newflow::CreateOrUpdateSalesforceLead).not_to receive(:call)

      described_class.call(user: user)

      expect(report.reload.salesforce_pushed_at).to be_nil
    end

    it 'only updates which_books' do
      user = create_user(which_books: 'Biology;Astronomy')

      described_class.call(user: user, add: ['Psychology'], remove: ['Biology'])

      expect(user.reload.which_books).to eq('Astronomy;Psychology')
    end
  end

  context 'with the kill switch off' do
    before { allow(Settings::Salesforce).to receive(:push_book_interest_enabled).and_return(false) }

    it 'only updates which_books and never calls sfapi' do
      user = create_user(salesforce_contact_id: '003A', which_books: 'Biology')

      described_class.call(user: user, add: ['Psychology'], remove: ['Biology'])

      expect(WebMock).not_to have_requested(:post, url)
      expect(user.reload.which_books).to eq('Psychology')
    end
  end

  describe '.call_for_all_unpushed' do
    it 'pushes every user with unsent considering answers and no one else' do
      with_answer = create_user(salesforce_contact_id: '003A')
      without = create_user(salesforce_contact_id: '003Z')
      create_report(with_answer)
      create_report(without, salesforce_pushed_at: 1.day.ago)
      stub_interest(subject_interest: ['Biology'])

      expect(described_class.call_for_all_unpushed.outputs.pushed_user_count).to eq(1)
      expect(WebMock).to have_requested(:post, url).once
    end

    it 'reports an outage to Sentry once, not once per user' do
      2.times { create_report(create_user(salesforce_contact_id: "003#{SecureRandom.hex(4)}")) }
      stub_request(:post, url).to_return(status: 502, body: '{}')

      described_class.call_for_all_unpushed

      expect(Sentry).to have_received(:capture_message).once
    end
  end

  it 'leaves considering rows out of the adoption push scope' do
    create_report(create_user)

    expect(AdoptionReport.pushable).to be_empty
  end
end

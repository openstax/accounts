require 'webmock/rspec'

# Stubs sfapi's adoptions payload so specs never reach a real service.
module SfapiHelpers
  SFAPI_BASE = 'https://sfapi.test/api/v1'.freeze

  def sfapi_adoption(book: 'Biology', title: nil, school_year: SchoolYear.current, students: 50, savings: 5000.0,
                     how_using: 'As the core textbook for my course', confirmation_type: 'OpenStax Confirmed Adoption',
                     confirmation_date: '2026-09-01', base_year: nil, school: 'Rice University', book_id: nil)
    base_year ||= SchoolYear.base_year_from_string(school_year)
    {
      'id' => "a0A#{SecureRandom.hex(7)}",
      'book' => book && { 'id' => book_id || "a0B#{SecureRandom.hex(7)}", 'name' => book,
                          'official_name' => title || book },
      'base_year' => base_year,
      'school_year' => school_year,
      'school' => school,
      'confirmation_type' => confirmation_type,
      'students' => students,
      'savings' => savings,
      'how_using' => how_using,
      'confirmation_date' => confirmation_date
    }
  end

  def sfapi_adoptions_payload(rows)
    {
      'count' => rows.size, 'contact_id' => '003000000000001', 'base_year' => SchoolYear.base_year_for,
      'first_year_adopting_openstax' => nil,
      'total_students' => rows.sum { |row| row['students'].to_i },
      'total_savings' => rows.sum { |row| row['savings'].to_f },
      'adoptions' => rows
    }
  end

  # Titles fall back to the CMS book list, which specs must never fetch.
  def stub_cms_book_list
    stub_request(:get, %r{\Ahttps://cms-dev\.openstax\.org/}).to_return(status: 200, body: '{"items":[]}')
  end

  # Gives the user a Contact id (sfapi is only asked for users who have one) and stubs the read.
  def stub_sfapi_adoptions(user, rows = [])
    stub_cms_book_list
    user.update_column(:salesforce_contact_id, '003000000000001') if user.salesforce_contact_id.blank?
    stub_request(:get, "#{SFAPI_BASE}/adoptions").with(query: { accounts_uuid: user.uuid })
      .to_return(status: 200, body: sfapi_adoptions_payload(rows).to_json, headers: { 'Content-Type' => 'application/json' })
  end

  def stub_sfapi_adoptions_down(user, status: 502)
    user.update_column(:salesforce_contact_id, '003000000000001') if user.salesforce_contact_id.blank?
    stub_request(:get, "#{SFAPI_BASE}/adoptions").with(query: { accounts_uuid: user.uuid })
      .to_return(status: status, body: '{"code":502,"detail":"x"}')
  end
end

RSpec.configure do |config|
  config.include SfapiHelpers
  config.before do
    stub_cms_book_list
    stub_request(:post, %r{\Ahttps://[^/]*salesforce\.com/services/oauth2/token})
      .to_return(status: 200, body: { access_token: 'x', instance_url: 'https://example.my.salesforce.com' }.to_json,
                 headers: { 'Content-Type' => 'application/json' })
  end
end

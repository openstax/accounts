require 'rails_helper'

describe UpdateSchoolSalesforceInfo, type: :routine do
  let(:export_url) { %r{\Ahttps://sfapi\.test/api/v1/schools/export} }

  def row_for(school, **changes)
    described_class::SFAPI_TO_DB_COLUMNS_MAP
      .transform_values { |column| school.public_send(column) }
      .merge('id' => school.salesforce_id, 'is_deleted' => false, 'merged_into_id' => nil)
      .merge(changes.stringify_keys)
  end

  def stub_pages(*pages)
    responses = pages.each_with_index.map do |rows, index|
      last = index == pages.size - 1
      { status: 200, body: { count: rows.size, schools: rows, next_after_id: (rows.last['id'] unless last) }.to_json }
    end
    stub_request(:get, export_url).to_return(*responses)
  end

  let!(:school) { FactoryBot.create :school }

  it 'creates new schools and updates changed ones, across pages' do
    new_school = FactoryBot.build :school
    stub_pages [row_for(school, name: 'New Name', assignable_integrated: true)], [row_for(new_school)]

    described_class.call

    expect(school.reload).to have_attributes(name: 'New Name', assignable_integrated: true)
    created = School.find_by!(salesforce_id: new_school.salesforce_id)
    expect(created.attributes.except('id', 'created_at', 'updated_at')).to(
      eq new_school.attributes.except('id', 'created_at', 'updated_at')
    )
    expect(a_request(:get, export_url).with(query: { after_id: school.salesforce_id })).to have_been_made.once
  end

  it 'writes nothing when nothing changed' do
    stub_pages [row_for(school)]

    expect(School).not_to receive(:import)

    described_class.call
  end

  it 'keeps what we have when sfapi does not know a value yet' do
    school.update!(is_kip: true, location: 'Domestic')
    stub_pages [row_for(school, is_kip: nil, school_location: nil)]

    described_class.call

    expect(school.reload).to have_attributes(is_kip: true, location: 'Domestic')
  end

  it 'creates a school whose newer fields sfapi does not know yet' do
    new_school = FactoryBot.build :school
    stub_pages [row_for(school), row_for(new_school, country: nil, is_kip: nil, is_child_of_kip: nil)]

    described_class.call

    expect(School.find_by!(salesforce_id: new_school.salesforce_id)).to have_attributes(
      country: 'United States', is_kip: false, is_child_of_kip: false
    )
  end

  context 'a school that left Salesforce' do
    let(:gone) { FactoryBot.create :school }
    let!(:user) { FactoryBot.create :user, school: gone }

    it 'moves its users to the school it was merged into, following later merges' do
      middle = FactoryBot.build :school
      stub_pages [
        row_for(school),
        row_for(gone, is_deleted: true, merged_into_id: middle.salesforce_id),
        row_for(middle, is_deleted: true, merged_into_id: school.salesforce_id)
      ]

      described_class.call

      expect(user.reload.school_id).to eq school.id
      expect(School.exists?(gone.id)).to be false
    end

    it 'detaches its users and warns when it was deleted without a merge' do
      stub_pages [row_for(school), row_for(gone, is_deleted: true)]
      expect(Sentry).to receive(:capture_message).with(/no merge winner/, hash_including(level: :warning))

      described_class.call

      expect(user.reload.school_id).to be_nil
      expect(School.exists?(gone.id)).to be false
    end

    it 'treats a school sfapi has never seen the same way' do
      stub_pages [row_for(school)]

      described_class.call

      expect(user.reload.school_id).to be_nil
    end

    it 'does not loop on a merge cycle' do
      other = FactoryBot.build :school
      stub_pages [
        row_for(school),
        row_for(gone, is_deleted: true, merged_into_id: other.salesforce_id),
        row_for(other, is_deleted: true, merged_into_id: gone.salesforce_id)
      ]

      described_class.call

      expect(user.reload.school_id).to be_nil
    end
  end

  context 'when sfapi has an incomplete copy' do
    it 'removes nothing if too many schools are missing' do
      schools = FactoryBot.create_list(:school, 11)
      stub_pages [row_for(school)]
      expect(Sentry).to receive(:capture_message).with(/too many schools/, hash_including(level: :warning))

      described_class.call

      expect(School.where(id: schools.map(&:id)).count).to eq 11
    end

    it 'fails without touching anything when the list is empty' do
      stub_pages []

      expect { described_class.call }.to raise_error(/no schools/)
      expect(School.exists?(school.id)).to be true
    end

    it 'removes nothing when a later page fails, and marks the check-in as failed' do
      gone = FactoryBot.create :school
      stub_request(:get, export_url).to_return(
        { status: 200, body: { schools: [row_for(school)], next_after_id: school.salesforce_id }.to_json },
        { status: 503 }
      )
      allow(Sentry).to receive(:capture_check_in).and_return('id')

      expect { described_class.call }.to raise_error(Sfapi::Unavailable)

      expect(School.exists?(gone.id)).to be true
      expect(Sentry).to have_received(:capture_check_in).with(
        described_class::CHECK_IN_SLUG, :error, check_in_id: 'id'
      )
    end
  end
end

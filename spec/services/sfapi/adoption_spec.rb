require 'rails_helper'

RSpec.describe Sfapi::Adoption do
  it 'reads the school year from base_year when the label is missing' do
    adoption = described_class.new({ 'base_year' => 2026 })

    expect(adoption.school_year_start).to eq(2026)
    expect(adoption.school_year_label).to eq('2026 - 27')
  end

  it 'reads the start year from the label when base_year is missing' do
    adoption = described_class.new({ 'school_year' => '2024 - 25' })

    expect(adoption.school_year_start).to eq(2024)
  end

  it 'has no school year when it has neither' do
    adoption = described_class.new({})

    expect(adoption.school_year_start).to be_nil
    expect(adoption.school_year_label).to be_nil
  end

  it 'tolerates nulls and bad values' do
    adoption = described_class.new({ 'students' => nil, 'savings' => nil, 'confirmation_date' => 'not a date', 'book' => nil })

    expect(adoption).to have_attributes(students: nil, savings: nil, confirmation_date: nil, title: nil)
  end

  it 'is confirmed only for the OpenStax confirmation type' do
    expect(described_class.new({ 'confirmation_type' => 'OpenStax Confirmed Adoption' })).to be_confirmed
    expect(described_class.new({ 'confirmation_type' => 'Third Party' })).not_to be_confirmed
  end
end

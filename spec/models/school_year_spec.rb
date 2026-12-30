require 'rails_helper'

RSpec.describe SchoolYear do
  include ActiveSupport::Testing::TimeHelpers

  describe '.base_year_for' do
    it 'returns the current year when date is after July 1' do
      date = Date.new(2025, 9, 5)
      expect(described_class.base_year_for(date)).to eq(2025)
    end

    it 'returns previous year when date is before July 1' do
      date = Date.new(2025, 5, 1)
      expect(described_class.base_year_for(date)).to eq(2024)
    end

    it 'starts the new school year on July 1' do
      expect(described_class.base_year_for(Date.new(2026, 7, 1))).to eq(2026)
      expect(described_class.current(Date.new(2026, 7, 1))).to eq('2026 - 27')
    end

    it 'ends the school year on June 30' do
      expect(described_class.base_year_for(Date.new(2026, 6, 30))).to eq(2025)
      expect(described_class.current(Date.new(2026, 6, 30))).to eq('2025 - 26')
    end
  end

  describe '.label_for' do
    it 'formats the school year correctly' do
      expect(described_class.label_for(2025)).to eq('2025 - 26')
    end
  end

  describe '.current' do
    it 'delegates to base_year_for and label_for' do
      travel_to Time.zone.local(2025, 11, 1)
      expect(described_class.current).to eq('2025 - 26')
      travel_back
    end
  end

  describe '.base_year_from_string' do
    it 'parses the base year from a formatted string' do
      expect(described_class.base_year_from_string('2023 - 24')).to eq(2023)
    end

    it 'returns nil for malformed strings' do
      expect(described_class.base_year_from_string('unknown')).to be_nil
    end
  end

  describe '.short_label_for' do
    it 'formats the ending year with a leading apostrophe' do
      expect(described_class.short_label_for(2026)).to eq("'27")
    end

    it 'handles a year-end rollover' do
      expect(described_class.short_label_for(2099)).to eq("'00")
    end
  end
end

module Sfapi
  # Made-up adoptions for development and the dev site when they have no sfapi to ask, so the
  # account pages can be built against realistic data. Shaped like sfapi's GET /adoptions.
  class SampleAdoptions
    ENVIRONMENTS = %w[development dev].freeze

    # [book, school years ago, students, savings]
    ROWS = [
      ['Biology', 0, 120, 9_600.0],
      ['Biology', 1, 95, 7_600.0],
      ['College Algebra', 1, 60, 4_800.0]
    ].freeze

    def self.enabled?
      ENVIRONMENTS.include?(Rails.application.secrets.environment_name) && !Client.configured?
    end

    def self.payload
      { 'adoptions' => ROWS.each_with_index.map { |row, index| adoption(index, *row) } }
    end

    def self.adoption(index, book, years_ago, students, savings)
      base_year = SchoolYear.base_year_for - years_ago
      {
        'id' => "sample-#{index}",
        'book' => { 'id' => "sample-book-#{index}", 'name' => book, 'official_name' => book },
        'base_year' => base_year,
        'school_year' => SchoolYear.label_for(base_year),
        'school' => 'Sample University',
        'confirmation_type' => UserAdoptions::CONFIRMED,
        'students' => students,
        'savings' => savings,
        'how_using' => AdoptionReport::HOW_USING_OPTIONS.first,
        'confirmation_date' => Date.new(base_year, SchoolYear::START_MONTH, 1).iso8601
      }
    end
    private_class_method :adoption
  end
end

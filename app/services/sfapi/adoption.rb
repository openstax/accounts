require 'bigdecimal'

module Sfapi
  # One adoption as sfapi describes it. `book` is the local Book matched on salesforce_name.
  class Adoption
    attr_reader :id, :book_name, :official_name, :confirmation_type, :school, :how_using,
                :students, :savings, :confirmation_date, :book

    def initialize(attrs, book: nil, catalog_titles: nil)
      attrs = (attrs || {}).with_indifferent_access
      sf_book = attrs[:book].is_a?(Hash) ? attrs[:book] : {}

      @id = attrs[:id]
      @book_name = sf_book[:name].presence
      @official_name = sf_book[:official_name].presence
      @sf_base_year = integer(attrs[:base_year])
      @sf_school_year = attrs[:school_year].presence
      @school = attrs[:school].presence
      @confirmation_type = attrs[:confirmation_type]
      @students = integer(attrs[:students])
      @savings = decimal(attrs[:savings])
      @how_using = attrs[:how_using].presence
      @confirmation_date = date(attrs[:confirmation_date])
      @book = book
      @catalog_titles = catalog_titles
    end

    def confirmed?
      confirmation_type == UserAdoptions::CONFIRMED
    end

    def base_year
      @sf_base_year
    end

    def school_year_start
      return base_year if base_year.present?

      year_prefix = @sf_school_year.to_s[/\A(\d{4})/, 1]
      Integer(year_prefix) if year_prefix.present?
    end

    def school_year_label
      return @sf_school_year if @sf_school_year.present?

      SchoolYear.label_for(school_year_start) if school_year_start
    end
    alias school_year school_year_label

    def title
      book&.title.presence ||
        catalog_title.presence ||
        official_name ||
        book_name
    end

    def book_key
      book_name || title
    end

    private

    def catalog_title
      return unless book_name

      @catalog_titles&.call&.dig(book_name)
    end

    def integer(value)
      Integer(value) if value.present?
    rescue ArgumentError, TypeError
      nil
    end

    def decimal(value)
      BigDecimal(value.to_s) if value.present?
    rescue ArgumentError
      nil
    end

    def date(value)
      value.to_date if value.present?
    rescue ArgumentError, NoMethodError
      nil
    end
  end
end

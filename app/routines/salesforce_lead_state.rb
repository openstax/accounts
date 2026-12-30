# Writes the state and country on a Lead as one pair.
#
# A blank country means we don't know it, and leaves both blank.
#
# Always the spelled-out names, never `StateCode`: Salesforce checks a code
# against the country already on the record, so a lead created under another
# country (Find Me A Home's Account is in the United Arab Emirates) rejects
# 'TX' even when 'United States' is in the same save.
module SalesforceLeadState
  UNITED_STATES = 'United States'.freeze
  US_TERRITORIES = 'United States Territory'.freeze
  VIRGIN_ISLANDS = 'United States Virgin Islands'.freeze
  TERRITORY_NAMES = ['American Samoa', 'Guam', 'Puerto Rico', VIRGIN_ISLANDS].freeze

  NAMES = US_STATES.each_slice(2).flat_map do |code, name|
    salesforce_name = code == 'VI' ? VIRGIN_ISLANDS : name
    [code, name, salesforce_name].map { |key| [key.downcase, salesforce_name] }
  end.to_h.freeze

  # A blank state clears the field, because `school.state` is `''` for schools
  # imported without one. An unrecognized state is skipped, but the old state
  # can't stay behind when the country changes.
  def self.assign(lead, state:, country:)
    return clear(lead) if country.blank?

    name = state.blank? ? state : NAMES[state.strip.downcase]
    country = US_TERRITORIES if country == UNITED_STATES && TERRITORY_NAMES.include?(name)

    lead.state = nil if lead.country != country
    lead.country = country
    return if name.nil?

    lead.state = name if name.blank? || [UNITED_STATES, US_TERRITORIES].include?(country)
  end

  # Salesforce fills in United States on a new lead even when `Country` is sent
  # blank. Only an explicitly blank `CountryCode` stops it, and assigning nil to an
  # unset attribute isn't a change, so it has to be marked as one to be sent.
  def self.clear(lead)
    lead.state = nil
    lead.country = nil
    lead.country_code_will_change! unless lead.persisted?
  end
  private_class_method :clear

  # Whether Salesforce refused a save over the state and nothing else.
  def self.rejected?(message)
    return false unless message.to_s.include?('FIELD_INTEGRITY_EXCEPTION')

    fields = message.scan(/"fields":\s*\[([^\]]*)\]/).flatten.flat_map { |list| list.scan(/"([^"]+)"/).flatten }
    fields.any? && (fields - %w[State StateCode]).empty?
  end
end

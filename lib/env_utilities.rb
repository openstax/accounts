module EnvUtilities
  class InvalidFlag < ArgumentError; end

  TRUE_VALUES = %w[true 1 yes y on].freeze
  FALSE_VALUES = %w[false 0 no n off].freeze

  def self.load_boolean(name:, default:)
    ENV.fetch(name, default).to_s == "true"
  end

  # Strict on/off parsing for flags that guard writes: a typo must stop the task,
  # not silently pick a side.
  def self.flag(name)
    value = ENV[name].to_s.strip.downcase
    return true if TRUE_VALUES.include?(value)
    return false if value.empty? || FALSE_VALUES.include?(value)

    raise InvalidFlag,
          "#{name}=#{ENV[name].inspect} is not a valid value. " \
          "Use one of #{TRUE_VALUES.join(', ')} (on) or #{FALSE_VALUES.join(', ')} (off), " \
          'or leave it unset (off).'
  end
end

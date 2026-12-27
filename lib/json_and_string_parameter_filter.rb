class JsonAndStringParameterFilter
  def initialize(string_filters, json_key_filters, value_filters)
    @string_filters = string_filters.collect { |f| f.to_s }
    @json_key_filters = json_key_filters.collect { |f| f.to_s }
    @value_filters = value_filters

    @string_regexp = Regexp.new(@string_filters.join('|'), true)
    @json_key_regexp = Regexp.new(@json_key_filters.join('|'), true)
  end

  # Returns a redacted copy, looking inside nested objects and lists. A list
  # under a sensitive key is sensitive too.
  def redact(data, key_regexp, sensitive: false)
    case data
    when Hash
      data.to_h { |key, value| [key, redact(value, key_regexp, sensitive: key.to_s.match?(key_regexp))] }
    when Array
      data.map { |value| redact(value, key_regexp, sensitive: sensitive) }
    when String
      sensitive || @value_filters.any? { |filter| filter.call(data) } ? '[FILTERED]' : data
    else
      data
    end
  end

  def run(param_key, param_value)
    json_data = JSON.parse(param_key) rescue nil

    if json_data.is_a?(Hash) || json_data.is_a?(Array)
      param_key.replace(redact(json_data, @json_key_regexp).to_json)
      # no need to do anything with param_value as it's nil
    elsif param_value.is_a?(String)
      if param_key =~ @string_regexp
        utf8_encoded(param_value.gsub!(/^.*$/, '[FILTERED]'))
      else
        @value_filters.each do |value_filter|
          utf8_encoded(param_value.gsub!(/^.*$/, '[FILTERED]')) if value_filter.call(utf8_encoded(param_value))
        end
      end
    elsif param_value.is_a?(Hash)
      param_value.replace(redact(param_value, @string_regexp))
    end
  end

  def utf8_encoded(input)
    input.encode('UTF-8', 'binary', invalid: :replace, undef: :replace, replace: '')
  end
end

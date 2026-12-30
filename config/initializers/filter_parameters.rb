# Be sure to restart your server when you modify this file.

require 'string_parameter_filter'
require 'json_parameter_name_filter'

ActionDispatch::Request.prepend(JsonParameterNameFilter)

# First get all the filter parameters
filter_parameters = Rails.application.config.filter_parameters

# Get all the string filter parameters (these are used to match against the key
# of the parameters and filter the value
string_filters = filter_parameters.select { |p| p.is_a?(Symbol) || p.is_a?(String) }

# Get all the non string filter parameters
non_string_filters = filter_parameters - string_filters

# Implement a filter proc that also filters by value
value_filters = [Proc.new { |value| value =~ /^[^@]+@[^.]+\..+/ }]
filter = StringParameterFilter.new(string_filters, value_filters)

Rails.application.config.filter_parameters = [Proc.new do |k, v|
  filter.run(k, v)
end] + non_string_filters

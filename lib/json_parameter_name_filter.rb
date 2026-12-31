# A JSON body sent as a form arrives as parameter names like {"password":"hunter2"}. Rails'
# filters can only change values, so mask those parameters here, name and all. Real names never
# contain a double quote, and a body split on & or = leaves pieces that still do.
module JsonParameterNameFilter
  MASK = '[FILTERED]'.freeze

  def filtered_parameters
    parameters = super
    return parameters if parameters.none? { |name, _| json?(name) }

    parameters.reject { |name, _| json?(name) }.merge(MASK => MASK)
  end

  private

  def json?(name)
    name.to_s.include?('"')
  end
end

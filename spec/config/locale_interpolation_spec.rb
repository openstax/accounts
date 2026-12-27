require 'rails_helper'

describe 'locale interpolation' do
  def flatten(tree, prefix = nil)
    tree.each_with_object({}) do |(key, value), flat|
      path = [prefix, key].compact.join('.')
      value.is_a?(Hash) ? flat.merge!(flatten(value, path)) : flat[path] = value
    end
  end

  def app_strings(locale)
    Dir[Rails.root.join('config/locales/**/*.yml')].each_with_object({}) do |file, strings|
      tree = YAML.load(File.read(file))[locale]
      strings.merge!(flatten(tree)) if tree
    end
  end

  # A misspelled argument raises when the page renders, which only happens in that language.
  it 'uses no argument in Polish that the English string does not have' do
    english = app_strings('en')
    names = ->(string) { string.to_s.scan(/%\{(\w+)\}/).flatten }

    unknown = app_strings('pl').slice(*english.keys).filter_map do |key, polish|
      extra = names.call(polish) - names.call(english[key])
      "#{key}: #{extra.join(', ')}" if extra.any?
    end

    expect(unknown).to be_empty
  end
end

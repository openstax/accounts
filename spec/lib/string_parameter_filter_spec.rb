# -*- coding: utf-8 -*-
require 'rails_helper'
require 'string_parameter_filter'

describe StringParameterFilter do
  let!(:string_filters) { [:Email, :last_name, :password] }
  let!(:value_filters) { [Proc.new { |value| value =~ /^[^@]+@[^.]+\..+/ }] }

  let!(:filter) {
    StringParameterFilter.new(
      string_filters, value_filters)
  }

  let!(:params_1) {
    { "utf8" => "✓",
      "username" => "admin",
      "password" => "Pa$$word",
      "provider" => "identity",
      "email_address" => "admin@example.com",
      "other" => {
        "something" => "test@an.example.com"
      }
    }
  }

  let!(:params_3) { {
    "utf8" => "✓",
    "contact_info" => {
      "type" => "EmailAddress",
      "value" => "test@example.org" },
    "commit"=>"Add Email address"
  } }

  def do_filter(params)
    filtered_params = {}
    params.each do |key, value|
      key = key.dup
      value = value.dup if value.duplicable?
      filter.run(key, value)
      filtered_params[key] = value
    end
    filtered_params
  end

  it 'filters string parameters' do
    filtered_params = do_filter(params_1)

    expect(filtered_params).to eq({
      "utf8" => "✓",
      "username" => "admin",
      "password" => "[FILTERED]",
      "provider" => "identity",
      "email_address" => "[FILTERED]",
      "other" => {
        "something" => "[FILTERED]"
      }
    })
  end

  it 'filters lists in ordinary parameters' do
    params = { 'user' => { 'emails' => ['admin@example.com'], 'tags' => ['ok'] } }

    expect(do_filter(params)).to eq('user' => { 'emails' => ['[FILTERED]'], 'tags' => ['ok'] })
    expect(params['user']['emails']).to eq(['admin@example.com'])
  end

  it 'filters by value' do
    filtered_params = do_filter(params_3)

    expect(filtered_params).to eq({
      "utf8" => "✓",
      "contact_info" => {
        "type" => "EmailAddress",
        "value" => "[FILTERED]" },
      "commit"=>"Add Email address"
    })
  end
end

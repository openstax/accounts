# -*- coding: utf-8 -*-
require 'rails_helper'
require 'json_and_string_parameter_filter'

describe JsonAndStringParameterFilter do
  let!(:string_filters) { [:Email, :last_name, :password] }
  let!(:json_key_filters) { [:password] }
  let!(:value_filters) { [Proc.new { |value| value =~ /^[^@]+@[^.]+\..+/ }] }

  let!(:filter) {
    JsonAndStringParameterFilter.new(
      string_filters, json_key_filters, value_filters)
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

  let!(:params_2) { {
      "{\"email\":null,\"username\":\"student16\",\"password\":\"password\",\"other\":{\"me\":\"me@example.com\"}}" => nil
  } }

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

  it 'filters json parameters' do
    filtered_params = do_filter(params_2)

    expect(filtered_params).to eq({
      "{\"email\":null,\"username\":\"student16\",\"password\":\"[FILTERED]\",\"other\":{\"me\":\"[FILTERED]\"}}" => nil
    })
  end

  it 'accepts keys that parse as JSON but are not objects' do
    params = { '0' => 'admin@example.com', '-1' => nil, '1' => { 'password' => 'Pa$$word' } }

    expect(do_filter(params)).to eq(
      '0' => '[FILTERED]', '-1' => nil, '1' => { 'password' => '[FILTERED]' }
    )
  end

  {
    '[{"password":"secret"}]' => '[{"password":"[FILTERED]"}]',
    '[[{"password":"secret"}]]' => '[[{"password":"[FILTERED]"}]]',
    '["admin@example.com","ok",1]' => '["[FILTERED]","ok",1]',
    '{"users":[{"password":"secret","id":7}]}' => '{"users":[{"password":"[FILTERED]","id":7}]}',
    '{"password":["one","two"]}' => '{"password":["[FILTERED]","[FILTERED]"]}'
  }.each do |json, redacted|
    it "filters #{json}" do
      expect(do_filter(json => nil)).to eq(redacted => nil)
    end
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

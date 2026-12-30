source 'https://rubygems.org'

git_source(:github) do |repo_name|
  repo_name = "#{repo_name}/#{repo_name}" unless repo_name.include?("/")
  "https://github.com/#{repo_name}.git"
end

# Rails framework
gem 'rails', '6.1.7.10'
gem 'rails-i18n'

# Psych 4 (included in Ruby 3.1) breaks Rails < 7
# Remove this entry completely when updating to Rails 7
gem 'psych', '< 4'

# Logger 1.6+ removed the top-level ::Logger constant that Rails 6.1's
# LoggerThreadSafeLevel expects. Pin to < 1.6 until upgrading to Rails 7.
gem 'logger', '< 1.6'

# Reduces boot times through caching; required in config/boot.rb
gem 'bootsnap', require: false

# Threaded application server
# Pinned below puma 8 for now; that's a newer major bump than the current
# security-patch pass covers and hasn't been vetted against config/puma.rb.
gem 'puma', '~> 7.2'

# Prevent server memory from growing until OOM
gem 'puma_worker_killer'

# Knockout for embedded widgets
gem 'knockoutjs-rails'

# Using this branch in pattern library due to multiselect (until it's merged to master)
gem 'pattern-library', github: 'openstax/pattern-library', ref: 'c3dd0b2c8ed987f9089b7da302fb02d2fc4cd840'

# Lev framework - introduces two new concepts: Routines and Handlers
gem 'lev'
gem 'openstax_transaction_retry'
gem 'openstax_transaction_isolation'

# SCSS stylesheets
gem 'sass-rails'

# Bootstrap front-end framework
gem 'bootstrap-sass'

# Compass stylesheets
gem 'compass-rails'

# Prevent deprecation warning coming from Compass in Sass 3.4.20
gem 'sass', '3.4.19'
gem 'ffi', '< 1.17'

# CoffeeScript for .js.coffee assets and views
gem 'coffee-rails'

# JavaScript asset compiler
gem 'mini_racer'

# JavaScript asset compressor

# Nicely-styled static error pages
gem 'error_page_assets'

# Password hashing
gem 'bcrypt'

# OAuth provider
gem 'doorkeeper'

# OAuth clients
gem 'omniauth', '~> 1.9'
gem 'omniauth-identity'
gem 'omniauth-facebook'
gem 'omniauth-twitter'
gem 'omniauth-google-oauth2'

# Key-value store for caching
gem 'redis-rails'

# Utilities for OpenStax websites
gem 'openstax_utilities'

# API versioning and documentation
gem 'openstax_api'

# Notify developers of Exceptions in production
gem 'openstax_rescue_from'

# Sentry integration
gem 'sentry-ruby'
gem 'sentry-rails'
gem 'sentry-delayed_job'

# Background job status store
gem 'jobba'

# jQuery library
gem 'jquery-rails'

# Upserts
gem 'activerecord-import'

gem 'smarter_csv'

# API documentation
gem 'apipie-rails'
gem 'maruku'
gem 'rexml'

# Transitive dep of actiontext/capybara/etc. Pinned explicitly: nokogiri >= 1.19.0
# dropped Ruby 3.1 support, so 1.18.10 is the newest version installable here.
# Bump to >= 1.19 once this app moves to Ruby >= 3.2.
gem 'nokogiri', '~> 1.18.10'

gem 'jbuilder'

# Background job queueing
gem 'delayed_job_active_record'

# Run delayed_job workers with a control process in the foreground
gem 'delayed_job_worker_pool'

# Ensure background jobs unlock if a delayed_job worker crashes
gem 'delayed_job_heartbeat_plugin'

# Bot prevention
gem 'recaptcha'

# JSON Api builder
gem 'representable'

# Keyword search
gem 'keyword_search'

# ToS/PP management
gem 'fine_print'

# Send users back to the correct page after login
gem 'action_interceptor'

# PostgreSQL database
gem 'pg'

# Support systemd Type=notify services for puma and delayed_job
gem 'sd_notify', require: false

# Add P3P headers for IE
gem 'p3p'

# Font-Awesome for the asset pipeline
gem 'font-awesome-rails'

# Apply CSS stylesheets to emails
gem 'premailer-rails'

# Pagination
gem 'will_paginate'

# Datetime parsing
gem 'chronic'

# Salesforce
# >= 9.0 uses the client-credentials OAuth flow (Salesforce retires username-password in Spring '27);
# 10.0 follows converted Leads to their Contact and drops dead Lead fields
# 11.4 reads Contact.School_Change_Requested__c: the sync fails in an org where it is missing or unreadable
gem 'openstax_salesforce', '~> 11.4'

# Allows 'ap' alternative to 'pp', used in a mailer
gem 'awesome_print'

gem 'whenever', require: false

# Admin toggles
gem 'rails-settings-cached'
# Using a fork of rails-settings-ui that has a fix for Ruby 3+
gem 'rails-settings-ui', github: 'mwvolo/rails-settings-ui'

# Respond to ELB healthchecks in /ping and /ping/
gem 'openstax_healthcheck'

# Allow Accounts routes to be accessed under an /accounts prefix (for use in CloudFront)
gem 'openstax_path_prefixer', github: 'openstax/path_prefixer', ref: 'e3edfc70589bc90fcffba63b417260a88c1377d7'

# JWE library used by the SSO cookie
gem 'json-jwt'

# international country codes javascript plugin
gem 'intl-tel-input-rails', github: 'openstax/intl-tel-input-rails', branch: 'master'

# internationalization based on the `HTTP_ACCEPT_LANGUAGE` header sent by browsers
gem 'http_accept_language'

# Fast JSON parsing
gem 'oj'

# Replace JSON with Oj
gem 'oj_mimic_json'

# CORS for local testing/dev
gem 'rack-cors'

# Data visualization and query
gem 'blazer', '< 3.0'

# Product analysis, A/B testing
gem 'posthog-ruby', '~> 3.34.4'

group :development, :production do
  # Get env variables from .env file
  gem 'dotenv-rails'
end

group :development, :test do
  # Run specs in parallel
  gem 'parallel_tests'

  # Show failing parallel specs instantly
  gem 'rspec-instafail'

  # See config/initializers/04-debugger.rb
  #
  # Call 'debugger' anywhere in the code to stop execution and get a debugger console
  gem 'byebug', require: false
  # Debug in VS Code - these do not install properly on the latest OS X
  # gem 'ruby-debug-ide', require: false
  # gem 'debase', require: false

  # Use RSpec for tests
  gem 'rspec-rails'

  # Because `assigns` has been extracted from RSpec to a gem
  gem 'rails-controller-testing'

  # Fixture replacement
  gem 'factory_bot_rails'

  # fake data generation
  gem 'faker'

  # Time travel
  gem 'timecop'

  # Codecov integration
  gem 'codecov', require: false

  # Run specs when files change
  gem 'guard-rspec'
  gem 'guard-livereload', require: false

  # Stubs HTTP requests
  gem 'webmock'

  # Records HTTP requests
  gem 'vcr'

  # Lint ruby files
  gem 'rubocop', require: false

  # Lint RSpec files
  gem 'rubocop-rspec'

  gem 'faraday'

  gem 'faraday_middleware'
end

group :development do
  # See updates in development to reload rails
  gem 'listen'

  # Access an IRB console on exception pages or by using <%= console %> in views
  gem 'web-console'

  gem 'i18n-tasks'

  # Generate Entity-Relationship Diagrams for Rails applications
  gem 'rails-erd'

  # "RailsPanel" — Chrome/Firefox extension for Rails development
  gem 'meta_request'
end

group :test do
  # Fixes https://discuss.rubyonrails.org/t/invalid-domain-example-com-in-rspec-after-changing-session-store-to-domain-all/81922/1
  gem 'cgi'

  # RSpec matchers for convenience
  gem 'shoulda-matchers'

  # Test database cleanup gem with multiple strategies
  gem 'database_cleaner'

  gem 'db-query-matchers'

  # Run feature tests with Capybara + Selenium; choose which driver gems to use
  # based on test environment.
  gem 'capybara'
  # >= 4.11 for Selenium Manager, which resolves chromedriver itself. This replaced
  # the webdrivers gem, which pinned selenium-webdriver < 4.11 and downloaded drivers
  # from an endpoint Google retired for Chrome >= 115.
  gem 'selenium-webdriver', '>= 4.11', require: false

  # Testing emails
  gem 'capybara-email'

  # Fake in-memory Redis for testing
  gem 'fakeredis', require: 'fakeredis/rspec'

  gem 'launchy'

  gem 'capybara-screenshot', require: false

  gem 'whenever-test'
end

group :production, :test do
  # AWS SES integration
  gem 'aws-sdk-rails'

  # Verifies the signatures on SES event notifications (SesEventsController)
  gem 'aws-sdk-sns', require: false
end

group :production do
  # Used to backup the database before migrations
  gem 'aws-sdk-rds', require: false

  # Used to record a lifecycle action heartbeat after creating the RDS snapshot before migrating
  gem 'aws-sdk-autoscaling', require: false

  # Used to send custom delayed_job metrics to Cloudwatch
  gem 'aws-sdk-cloudwatch', require: false

  # Consistent logging
  gem 'lograge'
end

gem "terser", "~> 1.2"

# Pin css_parser (transitive via premailer-rails -> premailer) explicitly so the
# flagged 1.19.0 doesn't drift back down and the version ceiling is documented in
# one place. 1.22.0 fixes CVE-2026-44312 (improper HTTPS certificate validation /
# MITM; the 1.x line was patched in 1.22.0). The remaining SSRF + local-file-
# disclosure advisory, CVE-2026-53727, is only fixed in css_parser 3.0.0 -- and
# 2.x/3.x require Ruby >= 3.3 while this app runs 3.1.6, so we cannot reach it
# without first bumping the app's Ruby. Ceiling here is our Ruby version, not
# css_parser: bump to '~> 3.0' once this app is on Ruby >= 3.3.
gem 'css_parser', '~> 1.22'

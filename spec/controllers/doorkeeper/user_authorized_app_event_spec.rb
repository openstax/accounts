require 'rails_helper'

RSpec.describe Doorkeeper::AuthorizationsController, 'user_authorized_app event', type: :controller do
  let(:user) { FactoryBot.create(:user, :terms_agreed) }
  let(:app) { FactoryBot.create(:doorkeeper_application) }
  let(:trusted_app) { FactoryBot.create(:doorkeeper_application, :trusted) }

  before do
    allow(controller).to receive(:current_resource_owner).and_return(user)
    allow(OXPosthog).to receive(:log)
  end

  def authorize_params(application, overrides = {})
    {
      client_id: application.uid,
      redirect_uri: application.redirect_uri,
      response_type: 'code'
    }.merge(overrides)
  end

  it 'logs user_authorized_app when the user approves the consent screen' do
    post :create, params: authorize_params(app)

    expect(response).to be_redirect
    expect(OXPosthog).to have_received(:log).with(user, 'user_authorized_app', client_app: app.name)
  end

  it 'logs user_authorized_app when an app that skips the consent screen authorizes' do
    get :new, params: authorize_params(trusted_app)

    expect(response).to be_redirect
    expect(OXPosthog).to have_received(:log).with(user, 'user_authorized_app', client_app: trusted_app.name)
  end

  it 'logs nothing when the consent screen is only rendered' do
    get :new, params: authorize_params(app)

    expect(response).to have_http_status(:ok)
    expect(OXPosthog).not_to have_received(:log)
  end

  it 'logs nothing when the authorization request is invalid' do
    post :create, params: authorize_params(app, redirect_uri: 'https://evil.example/callback')

    expect(OXPosthog).not_to have_received(:log)
  end

  it 'logs nothing when the user denies the request' do
    delete :destroy, params: authorize_params(app)

    expect(OXPosthog).not_to have_received(:log)
  end

  it 'still redirects and reports to Sentry when the event cannot be built' do
    app
    allow_any_instance_of(Doorkeeper::Application).to receive(:name).and_raise(StandardError, 'boom')
    allow(Sentry).to receive(:capture_exception)

    post :create, params: authorize_params(app)

    expect(response).to be_redirect
    expect(Sentry).to have_received(:capture_exception)
  end
end

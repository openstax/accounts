require 'rails_helper'

describe Api::V1::ApplicationRolesController, type: :controller, api: true, version: :v1 do
  let(:reader) do
    FactoryBot.create :doorkeeper_application, name: 'hallpass', can_read_application_roles: true
  end
  let(:token) do
    FactoryBot.create :doorkeeper_access_token, application: reader, resource_owner_id: nil
  end
  let(:staxpass) { FactoryBot.create :doorkeeper_application, name: 'staxpass' }
  let(:rosa) { FactoryBot.create :user, first_name: 'Rosa', last_name: 'Diaz' }

  before do
    FactoryBot.create :email_address, user: rosa, value: 'rosa@example.org', verified: true
    FactoryBot.create :email_address, user: rosa, value: 'typo@example.org', verified: false
    FactoryBot.create :application_user, application: staxpass, user: rosa, roles: ['admin', '', 'admin-read']
    FactoryBot.create :application_user, application: staxpass, roles: []
    FactoryBot.create :application_user, application: staxpass, roles: ['']
  end

  it 'lists every application with the people who have a role on it, and the administrators' do
    administrator = FactoryBot.create :user, :admin

    api_get :index, token

    expect(response).to have_http_status(:ok)
    body = response.body_as_hash
    expect(body[:applications]).to eq [
      { id: reader.id, name: 'hallpass', users: [] },
      { id: staxpass.id, name: 'staxpass', users: [
        { uuid: rosa.uuid, name: rosa.name, emails: ['rosa@example.org'], roles: %w[admin admin-read] }
      ] }
    ]
    expect(body[:administrators]).to eq [{ uuid: administrator.uuid, name: administrator.name, emails: [] }]
  end

  it 'runs the same number of queries however many people have roles' do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') do
        ListApplicationRoleHolders.call
      end
      queries
    end
    before = count.call
    3.times { FactoryBot.create :application_user, application: staxpass, roles: ['admin'] }

    expect(count.call).to eq before
  end

  it 'refuses an application without the permission' do
    reader.update!(can_read_application_roles: false)
    api_get :index, token
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include 'staxpass'
  end

  it "refuses a user's token, even through an application with the permission" do
    user_token = FactoryBot.create :doorkeeper_access_token,
                                   application: reader,
                                   resource_owner_id: FactoryBot.create(:user, :admin).id
    api_get :index, user_token
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include 'staxpass'
  end

  it 'refuses a request with no token' do
    api_get :index, nil
    expect(response).to have_http_status(:forbidden)
    expect(response.body).not_to include 'staxpass'
  end
end

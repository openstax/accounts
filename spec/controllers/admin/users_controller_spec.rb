require 'rails_helper'

describe Admin::UsersController, type: :controller do
  let!(:user) { FactoryBot.create :user }
  let!(:identity) { FactoryBot.create :identity, user: user }
  let(:admin) { FactoryBot.create :user, :admin, :terms_agreed }

  before(:each) do
    controller.sign_in! admin
  end

  describe 'GET #edit PIN email delivery panel' do
    render_views

    before { Rails.cache.clear }

    it 'shows each address\'s PIN email history and the overall deliverability' do
      email = FactoryBot.create(:email_address, user: user, verified: false)
      delivered = EmailDelivery.track_signup_confirmation!(email)
      delivered.update!(created_at: 2.hours.ago)
      delivered.advance!(:delivered, detail: '250 OK', delivered_at: 2.hours.ago + 7)
      EmailDelivery.track_signup_confirmation!(email).advance!(
        :bounced, detail: 'Permanent/General: smtp; 550 5.1.1 user unknown'
      )

      get :edit, params: { id: user.id }

      expect(response.body).to include('PIN email:')
      expect(response.body).to include('Bounced')
      expect(response.body).to include('550 5.1.1 user unknown')
      expect(response.body).to include('Check the address for a typo')
      expect(response.body).to include('7s')
      expect(response.body).to include('All PIN emails, last 7 days:')
      expect(response.body).to include('SES event tracking is not configured here')
    end
  end

  describe 'PUT #update' do
    it 'updates a user' do
      put :update, params: {
        id: user.id,
        user: {
          first_name: 'Malik',
          last_name: 'Kristensen',
          email_address: 'malik@example.org',
          is_administrator: '1',
          faculty_status: 'rejected_faculty',
          school_type: 'college',
          password: 'si4eeSai',
          password_confirmation: 'si4eeSai'
        }
      }
      user.reload
      expect(user.first_name).to eq 'Malik'
      expect(user.last_name).to eq 'Kristensen'
      expect(user.full_name).to eq 'Malik Kristensen'
      expect(user.email_addresses.first.value).to eq 'malik@example.org'
      expect(user).to be_is_administrator
      expect(user).to be_rejected_faculty
      expect(user).to be_college
      expect(user.identity.authenticate('si4eeSai')).to eq user.identity
    end

    it 'sends educator_faculty_status_changed once with source admin' do
      allow(OXPosthog).to receive(:log)

      put :update, params: { id: user.id, user: { faculty_status: 'rejected_faculty' } }

      expect(OXPosthog).to have_received(:log).once.with(
        user, 'educator_faculty_status_changed',
        from: User::NO_FACULTY_INFO, to: User::REJECTED_FACULTY, source: 'admin'
      )
    end
  end

  describe 'PUT #update self-reported school' do
    it 'links a picked school and stores its canonical name' do
      other_user = FactoryBot.create :user, school: nil, self_reported_school: nil
      school = FactoryBot.create :school, name: 'Rice University'

      put :update, params: {
        id: other_user.id,
        user: { self_reported_school: 'Rice', school_id: school.id.to_s }
      }

      other_user.reload
      expect(other_user.school).to eq school
      expect(other_user.self_reported_school).to eq 'Rice University'
    end

    it 'stores free text with no link when no suggestion is picked' do
      other_user = FactoryBot.create :user, school: nil, self_reported_school: nil

      put :update, params: {
        id: other_user.id,
        user: { self_reported_school: 'Hogwarts Academy', school_id: '' }
      }

      other_user.reload
      expect(other_user.school).to be_nil
      expect(other_user.self_reported_school).to eq 'Hogwarts Academy'
    end

    it 'clears both the link and the name when the field is emptied' do
      school = FactoryBot.create :school
      other_user = FactoryBot.create :user, school: school, self_reported_school: school.name

      put :update, params: {
        id: other_user.id,
        user: { self_reported_school: '', school_id: '' }
      }

      other_user.reload
      expect(other_user.school).to be_nil
      expect(other_user.self_reported_school).to be_nil
    end

    it 'leaves the school alone when the request omits the school fields' do
      school = FactoryBot.create :school
      other_user = FactoryBot.create :user, school: school, self_reported_school: school.name

      expect(UpdateSelfReportedSchool).not_to receive(:call)

      put :update, params: { id: other_user.id, user: { is_test: true } }

      other_user.reload
      expect(other_user.school).to eq school
      expect(other_user.self_reported_school).to eq school.name
    end

    it 'leaves the school alone when the form is submitted unchanged' do
      other_user = FactoryBot.create :user, school: nil, self_reported_school: 'Existing School'

      expect(UpdateSelfReportedSchool).not_to receive(:call)

      put :update, params: {
        id: other_user.id,
        user: { self_reported_school: 'Existing School', school_id: '' }
      }
    end
  end

  describe 'application_users roles' do
    it 'strips blank entries out of the comma-separated roles input' do
      application = FactoryBot.create :doorkeeper_application
      application_user = FactoryBot.create :application_user, application: application, user: user

      put :update, params: {
        id: user.id,
        user: { username: user.username },
        application_users: {
          '0' => { application_id: application.id.to_s, roles: 'instructor, ,student' }
        }
      }

      expect(application_user.reload.roles).to eq ['instructor', 'student']
    end
  end

  describe 'trusted lauch removal' do
    it 'removes all the external uuids' do
      user.external_uuids.create!({ uuid: SecureRandom.uuid })
      put :update, params: {
        id: user.id,
        user: { keep_external_uuids: '0' }
      }

      expect(user.external_uuids.reload.none?).to be true
    end
  end

  describe 'POST #become' do
    it 'signs the admin in as the user without stamping last_signed_in_at' do
      expect { post :become, params: { id: user.id } }.not_to change { user.reload.last_signed_in_at }
      expect(controller.current_user).to eq user
    end
  end

  describe "PUT #mark_users_updated" do
    it "should update unread_updates at a button push" do
      FactoryBot.create :application_user, unread_updates: 1
      FactoryBot.create :application_user, unread_updates: 3

      put :mark_users_updated

      expect(ApplicationUser.all.map(&:unread_updates)).to contain_exactly(2,4)
    end
  end

end

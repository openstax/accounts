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

    it 'leaves the cookie opt-out and KIP flag alone' do
      user.update!(opt_out_of_cookies: true, is_kip: true)

      put :update, params: { id: user.id, user: { first_name: 'Malik' } }

      user.reload
      expect(user.first_name).to eq 'Malik'
      expect(user.opt_out_of_cookies).to be true
      expect(user.is_kip).to be true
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

  describe 'PUT #update cookie preferences' do
    let(:all_off) { User::OPTIONAL_CONSENT_CATEGORIES.index_with('0') }
    let(:log) { SecurityLog.consent_preferences_updated_by_admin }

    it 'saves the choices and logs the old and new values against the user' do
      old_preferences = user.reload.consent_preferences

      put :update, params: {
        id: user.id, user: { consent_preferences: all_off.merge('analytics' => '1', 'bogus' => '1') }
      }

      new_preferences = {
        'accepted' => %w[necessary analytics],
        'rejected' => %w[functional performance advertisement other]
      }
      expect(user.reload.consent_preferences).to eq new_preferences
      expect(log.count).to eq 1
      expect(log.first.user).to eq user
      expect(log.first.event_data).to include(
        'admin_id' => admin.id, 'old_preferences' => old_preferences, 'new_preferences' => new_preferences
      )
    end

    it 'leaves them alone when the form does not send them' do
      user.update!(consent_preferences: nil)

      put :update, params: { id: user.id, user: { first_name: 'Malik' } }

      expect(user.reload.consent_preferences).to be_nil
      expect(log).to be_empty
    end

    it 'logs nothing when the choices are the ones already recorded' do
      user.update!(consent_preferences: {
        accepted: ['necessary'], rejected: User::OPTIONAL_CONSENT_CATEGORIES
      })

      put :update, params: { id: user.id, user: { consent_preferences: all_off } }

      expect(log).to be_empty
    end
  end

  describe 'PUT #update when a step fails' do
    render_views

    def expect_edit_page_with(message)
      expect(response).to have_http_status(:ok)
      expect(response).to render_template(:edit)
      expect(CGI.unescapeHTML(response.body)).to include(message)
    end

    it 'shows why an email address with no mail domain was rejected' do
      allow(EmailDomainMxValidator).to receive(:check).and_return(false)

      put :update, params: {
        id: user.id, user: { first_name: 'Malik', email_address: 'malik@no-mail.example' }
      }

      expect_edit_page_with 'malik@no-mail.example is not a valid email address'
      expect(user.reload.first_name).not_to eq 'Malik'
      expect(user.email_addresses).to be_empty
    end

    it 'shows that an email address already belongs to another account' do
      FactoryBot.create :email_address, value: 'taken@example.org'

      put :update, params: { id: user.id, user: { email_address: 'taken@example.org' } }

      expect_edit_page_with 'Value has already been taken'
      expect(user.reload.email_addresses).to be_empty
    end

    it 'does not keep a new password when the email address is rejected' do
      allow(EmailDomainMxValidator).to receive(:check).and_return(false)

      put :update, params: {
        id: user.id, user: { password: 'si4eeSai', email_address: 'malik@no-mail.example' }
      }

      expect_edit_page_with 'Failed to add new email address'
      expect(user.identity.reload.authenticate('si4eeSai')).to be_falsey
    end

    it 'saves nothing when the password is rejected' do
      put :update, params: {
        id: user.id,
        user: { first_name: 'Malik', password: 'short', email_address: 'malik@example.org' }
      }

      expect_edit_page_with 'Failed to change password'
      expect(user.reload.first_name).not_to eq 'Malik'
      expect(user.email_addresses).to be_empty
    end

    it 'does not list an email address that a later failed step rolled back' do
      allow(OpenStax::Salesforce::Remote::Contact).to receive(:find).and_return(nil)

      put :update, params: {
        id: user.id,
        user: { email_address: 'malik@example.org', salesforce_contact_id: '003000000000001' }
      }

      expect_edit_page_with "Can't find a Salesforce contact"
      expect(user.reload.email_addresses).to be_empty
      expect(Capybara.string(response.body)).not_to have_css('li', text: 'malik@example.org')
    end

    it 'shows the recorded cookie preferences when a later failed step rolled back new ones' do
      allow(UpdateSelfReportedSchool).to receive(:call)
        .and_return(double(errors: [double(translate: 'no such school')]))

      put :update, params: {
        id: user.id,
        user: {
          consent_preferences: User::OPTIONAL_CONSENT_CATEGORIES.index_with('0'),
          self_reported_school: 'Rice University'
        }
      }

      expect_edit_page_with 'Failed to update self-reported school'
      expect(Capybara.string(response.body).find('#consent-preferences-current').text.squish)
        .to include('Accepted: Necessary, Analytics, Functional')
      expect(SecurityLog.consent_preferences_updated_by_admin).to be_empty
    end

    it 'still offers to remove external uuids that a later failed step rolled back' do
      user.external_uuids.create!(uuid: SecureRandom.uuid)
      allow(UpdateSelfReportedSchool).to receive(:call)
        .and_return(double(errors: [double(translate: 'no such school')]))

      put :update, params: {
        id: user.id,
        user: { keep_external_uuids: '0', self_reported_school: 'Rice University' }
      }

      expect_edit_page_with 'Failed to update self-reported school'
      expect(user.external_uuids.reload).to be_present
      expect(response.body).to include('Legacy External authentications?')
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

    it 'keeps a pending school change when the form is submitted unchanged' do
      requested = FactoryBot.create :school
      educator = FactoryBot.create :user, role: :instructor, salesforce_contact_id: '003CONTACT',
                                          self_reported_school: requested.name,
                                          requested_school: requested,
                                          school_change_requested_at: Time.current

      expect(UpdateSelfReportedSchool).not_to receive(:call)

      put :update, params: {
        id: educator.id,
        user: { self_reported_school: requested.name, school_id: requested.id.to_s }
      }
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

    context 'with the checkboxes and the other role box' do
      render_views

      let(:application) { FactoryBot.create :doorkeeper_application }

      def submit_roles(roles)
        put :update, params: {
          id: user.id,
          user: { username: user.username },
          application_users: { '0' => { application_id: application.id.to_s, roles: roles } }
        }
      end

      it 'saves the ticked roles' do
        submit_roles ['', 'Content Managers', 'admin']

        expect(user.application_users.find_by(application: application).roles)
          .to eq ['Content Managers', 'admin']
      end

      it 'saves a typed role nobody has yet, next to the ticked ones' do
        submit_roles ['admin', 'Research, Fundraising']

        expect(user.application_users.find_by(application: application).roles)
          .to eq ['admin', 'Research', 'Fundraising']
      end

      it 'offers the roles in use on that app, and how many people have each' do
        FactoryBot.create :application_user, application: application, roles: ['Editors']
        FactoryBot.create :application_user, application: application, roles: %w[Editors Research]
        FactoryBot.create :application_user, application: application, user: user, roles: ['Research']
        FactoryBot.create :application_user, roles: ['elsewhere']

        get :edit, params: { id: user.id }

        row = Nokogiri::HTML(response.body).at_css('#application-users-list .application-user')
        expect(row.css('label').map { |label| label.text.squish }).to eq ['Editors (2)', 'Research (2)']
        expect(row.css('input[checked]').pluck('value')).to eq ['Research']
      end

      it 'keeps both spellings when the user holds two that differ only in case' do
        application_user = FactoryBot.create :application_user,
                                             application: application, user: user,
                                             roles: %w[Admin admin]
        submit_roles %w[admin Admin]

        expect(application_user.reload.roles).to contain_exactly('admin', 'Admin')
      end

      it 'clears the roles when every box is unticked' do
        application_user = FactoryBot.create :application_user,
                                             application: application, user: user, roles: ['admin']
        submit_roles ['']

        expect(application_user.reload.roles).to eq []
      end

      it "logs the role change in the user's own security log" do
        FactoryBot.create :application_user, application: application, user: user, roles: ['admin']
        submit_roles ['Content Managers']

        log = SecurityLog.where(user: user, event_type: :user_updated_by_admin).first
        expect(log.event_data).to include(
          'application_name' => application.name, 'roles_added' => ['Content Managers'],
          'roles_removed' => ['admin'], 'admin_id' => admin.id
        )
      end

      it 'logs an app being removed from the user' do
        FactoryBot.create :application_user, application: application, user: user, roles: ['admin']
        put :update, params: { id: user.id, user: { username: user.username } }

        log = SecurityLog.where(user: user, event_type: :user_updated_by_admin).first
        expect(log.event_data).to include('application_access' => 'removed', 'roles_removed' => ['admin'])
      end

      it 'logs nothing for the user when their roles did not change' do
        FactoryBot.create :application_user, application: application, user: user, roles: ['admin']
        submit_roles ['admin']

        expect(SecurityLog.where(user: user, event_type: :user_updated_by_admin)).to be_empty
      end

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

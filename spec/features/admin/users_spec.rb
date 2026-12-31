require 'rails_helper'

feature 'Admin user pages', js: true do
  context 'as an admin user' do
    before(:each) do
      @admin_user = create_admin_user
      visit '/'
      complete_newflow_log_in_screen('admin', 'password')
    end

    context "with a user with salesforce contact ID set" do
      before(:each) do
        @sf_user = create_user 'sf_user'
        @sf_user.update_attribute(:salesforce_contact_id, "booyah")
      end

      context 'full console' do
        it 'searches users and does not explode' do
          visit '/admin/users'
          click_button 'Search'

          expect(page).to have_no_content("We had some unexpected")

          page.all(:css, '.expand').each(&:click)

          expect(page).to have_content("Administrator |")
        end

        it 'shows the external id in the results' do
          external_id = FactoryBot.create(:external_id, user: @sf_user).external_id

          visit '/admin/users'
          click_button 'Search'

          expect(page).to have_css('td.external-id', text: external_id)
        end

        it "can bring up the edit page without exploding" do
          visit "/admin/users/#{@sf_user.id}/edit"
          expect(page).to have_no_content("We had some unexpected")
        end
      end

      context 'editing self-reported school' do
        it 'picks a suggestion from the autocomplete and links it' do
          FactoryBot.create :school, name: 'Rice University', city: 'Houston', state: 'TX'
          @sf_user.update!(school: nil, self_reported_school: nil)

          visit "/admin/users/#{@sf_user.id}/edit"
          fill_in 'user[self_reported_school]', with: 'Rice'

          expect(page).to have_css('.school-autocomplete-results li', text: 'Rice University')

          find('.school-autocomplete-results li', text: 'Rice University', match: :first).click
          click_button 'Save'

          expect(page).to have_no_content("We had some unexpected")
          expect(find_field('user[self_reported_school]').value).to eq 'Rice University'
          expect(@sf_user.reload.school.name).to eq 'Rice University'
        end
      end

      context 'popup console' do
        it 'searches users and does not explode' do
          Capybara.current_session.current_window.resize_to 1200, 1200
          visit '/'
          click_link 'Popup Console'
          wait_for_ajax(10) # for some reason this is slow
          click_link 'Users'
          click_button 'Search'

          expect(page).to have_no_content("We had some unexpected")

          page.all(:css, '.expand').each(&:click)

          expect(page).to have_content("#{@admin_user.full_name} Yes No Sign in as | Edit")
          expect(page).to have_content("#{@sf_user.full_name} No No Sign in as | Edit")
        end
      end
    end

    context 'user details page' do
      before(:each) do
        wait_for_successful_log_in
        @target_user = create_user('target_user')
      end

      it 'shows the self-reported "other" role name' do
        @target_user.update_attribute(:other_role_name, 'Curriculum Coordinator')

        visit "/admin/users/#{@target_user.id}/edit"

        expect(page).to have_content('Curriculum Coordinator')
      end

      it 'shows when the user last signed in, including "Never" when they have not' do
        visit "/admin/users/#{@target_user.id}/edit"
        expect(page).to have_content('Never')

        @target_user.update_column(:last_signed_in_at, Time.zone.local(2026, 1, 15, 10, 30))
        visit "/admin/users/#{@target_user.id}/edit"

        expect(page).to have_content('January 15, 2026')
      end

      it "shows the user's recorded consent choices" do
        visit "/admin/users/#{@target_user.id}/edit"

        expect(page).to have_content('Accepted: Necessary, Analytics, Functional')
        expect(page).to have_content('Rejected: Advertisement, Performance')
      end

      it 'says so when no consent preferences are recorded' do
        @target_user.update_column(:consent_preferences, nil)

        visit "/admin/users/#{@target_user.id}/edit"

        expect(page).to have_content('No preferences recorded')
      end

      it 'changes cookie preferences only after Change is clicked' do
        visit "/admin/users/#{@target_user.id}/edit"
        expect(page).to have_no_field('Advertisement')

        find('#change-consent-preferences').click
        expect(page).to have_field('Analytics', checked: true)
        uncheck 'Analytics'
        click_button 'Cancel change'
        expect(page).to have_css('.user-details-save-bar', text: 'No unsaved changes')

        find('#change-consent-preferences').click
        expect(page).to have_field('Analytics', checked: true)
        uncheck 'Analytics'
        check 'Advertisement'
        page.save_screenshot(ENV['CONSENT_SHOT']) if ENV['CONSENT_SHOT']
        click_button 'Save changes'

        expect(page).to have_content('successfully updated')
        expect(page).to have_content('Accepted: Necessary, Functional, Advertisement')
        expect(page).to have_content('Rejected: Analytics, Performance, Other')
      end

      it 'goes back to the recorded cookie preferences on cancel after a refused save' do
        visit "/admin/users/#{@target_user.id}/edit"
        find('#change-consent-preferences').click
        uncheck 'Analytics'
        fill_in 'Set new password', with: 'short'
        click_button 'Save changes'

        expect(page).to have_content('Failed to change password')
        expect(page).to have_field('Analytics', checked: false)

        click_button 'Cancel change'
        expect(page).to have_content('Accepted: Necessary, Analytics, Functional')
        find('#change-consent-preferences').click
        expect(page).to have_field('Analytics', checked: true)
      end

      context 'with a SheerID verification' do
        let!(:verification) do
          FactoryBot.create(:sheerid_verification,
                            current_step: SheeridVerification::VERIFIED,
                            organization_name: 'Rice University',
                            webhook_received_at: Time.current, webhook_count: 2)
        end

        let(:log_activity) do
          FactoryBot.create(:security_log, user: @target_user, event_type: :sheerid_webhook_received)
        end

        before do
          @target_user.update_column(:sheerid_verification_id, verification.verification_id)
        end

        it 'keeps the status visible and tucks the details behind a disclosure' do
          log_activity
          visit "/admin/users/#{@target_user.id}/edit"

          expect(page).to have_css('.sheerid-verification .label-success', text: 'Verified')
          expect(page).to have_css('.sheerid-verification code', text: verification.verification_id)
          expect(page).to have_no_css('.sheerid-verification__details', visible: :visible)
          expect(page).to have_no_text('SheerID webhook received')

          find('summary', text: 'Details and recent activity').click

          expect(page).to have_css('.sheerid-verification__details', text: 'Rice University')
          expect(page).to have_text('SheerID webhook received')
        end

        it 'offers only the details when there is no activity' do

          visit "/admin/users/#{@target_user.id}/edit"

          expect(page).to have_css('summary', text: /\ADetails\z/)
          expect(page).to have_no_text('Recent activity')
        end

        it 'offers no disclosure when there is nothing to show' do
          verification.destroy

          visit "/admin/users/#{@target_user.id}/edit"

          expect(page).to have_text('No webhook received yet')
          expect(page).to have_no_css('.sheerid-verification summary')
        end
      end

      it 'ticks a role other people already have on the app' do
        cms = FactoryBot.create :doorkeeper_application, name: 'OpenStax CMS'
        FactoryBot.create :application_user, application: cms, roles: ['admin', 'Content Managers']

        visit "/admin/users/#{@target_user.id}/edit"
        select 'OpenStax CMS', from: 'add-application-select'
        click_button 'Add app'
        check 'Content Managers (1)'
        click_button 'Save'

        expect(page).to have_content('successfully updated')
        expect(page).to have_checked_field('Content Managers (2)')
        expect(page).to have_unchecked_field('admin (1)')
        expect(@target_user.application_users.reload.first.roles).to eq ['Content Managers']
      end

      it 'asks before saving a role nobody has, and suggests the one it looks like' do
        cms = FactoryBot.create :doorkeeper_application, name: 'OpenStax CMS'
        FactoryBot.create :application_user, application: cms, roles: ['Content Managers']
        FactoryBot.create :application_user, application: cms, user: @target_user, roles: []
        visit "/admin/users/#{@target_user.id}/edit"

        fill_in 'Other role', with: 'content manager'
        dismiss_confirm(/Nobody has the role "content manager".*Did you mean "Content Managers"/) do
          click_button 'Save changes'
        end
        expect(page).to have_css('.user-details-save-bar', text: 'You have unsaved changes')

        fill_in 'Other role', with: 'Research'
        accept_confirm(/Nobody has the role "Research" on OpenStax CMS yet/) { click_button 'Save changes' }

        expect(page).to have_content('successfully updated')
        expect(page).to have_checked_field('Research (1)')
        expect(@target_user.application_users.reload.first.roles).to eq ['Research']
      end

      it 'says when there are unsaved changes and saves them from the bar' do
        visit "/admin/users/#{@target_user.id}/edit"
        expect(page).to have_css('.user-details-save-bar', text: 'No unsaved changes')

        fill_in 'First name', with: 'Malik'
        expect(page).to have_css('.user-details-save-bar.is-unsaved', text: 'You have unsaved changes')

        fill_in 'First name', with: @target_user.first_name
        expect(page).to have_css('.user-details-save-bar', text: 'No unsaved changes')

        fill_in 'First name', with: 'Malik'
        click_button 'Save changes'

        expect(page).to have_content('successfully updated')
        expect(page).to have_css('.user-details-save-bar', text: 'No unsaved changes')
        expect(@target_user.reload.first_name).to eq 'Malik'
      end

      it 'keeps the save bar in view at the top and the bottom of the page' do
        visit "/admin/users/#{@target_user.id}/edit"

        ['0', 'document.documentElement.scrollHeight'].each do |position|
          page.execute_script("window.scrollTo(0, #{position})")
          in_view = page.evaluate_script(<<~JS)
            (function() {
              var box = document.querySelector('.user-details-save-bar').getBoundingClientRect();
              return box.top >= 0 && box.bottom <= window.innerHeight + 1;
            })()
          JS
          expect(in_view).to be true
        end
      end

      it 'keeps the other edits and stays unsaved when the save is refused' do
        FactoryBot.create(:email_address, value: 'taken@example.org')
        visit "/admin/users/#{@target_user.id}/edit"

        select 'Administrator', from: 'Self-reported role'
        fill_in 'Self-reported school', with: 'Somewhere College'
        fill_in 'Add email address', with: 'taken@example.org'
        click_button 'Save changes'

        expect(page).to have_content('Failed to add new email address')
        expect(page).to have_css('.user-details-save-bar.is-unsaved')
        expect(page).to have_select('Self-reported role', selected: 'Administrator')
        expect(page).to have_field('Self-reported school', with: 'Somewhere College')

        fill_in 'Add email address', with: ''
        click_button 'Save changes'

        expect(page).to have_content('successfully updated')
        expect(@target_user.reload).to be_administrator
        expect(@target_user.self_reported_school).to eq 'Somewhere College'
      end

      it 'adds, edits and removes apps' do
        old_app = FactoryBot.create(:doorkeeper_application, name: 'Old App')
        new_app = FactoryBot.create(:doorkeeper_application, name: %q(New "App" <b>))
        FactoryBot.create(:application_user, user: @target_user, application: old_app, roles: ['admin'])
        visit "/admin/users/#{@target_user.id}/edit"

        old_row = find('.application-user', text: 'Old App')
        expect(old_row).to have_checked_field('admin (1)')
        accept_confirm { old_row.click_button 'Remove' }
        expect(page).to have_no_css('.application-user')

        select new_app.name, from: 'add-application-select'
        click_button 'Add app'
        find('.application-user input[type="text"]').set('editor, viewer')
        accept_confirm { click_button 'Save changes' }

        expect(page).to have_content('successfully updated')
        expect(page).to have_css('.application-user', text: new_app.name)
        expect(page).to have_checked_field('editor (1)')
        expect(page).to have_checked_field('viewer (1)')
        app_users = @target_user.reload.application_users
        expect(app_users.map(&:application)).to eq [new_app]
        expect(app_users.first.roles).to eq %w[editor viewer]
      end

      it 'keeps the submitted roles when the save is refused' do
        app = FactoryBot.create(:doorkeeper_application, name: 'StaxPass')
        FactoryBot.create(:application_user, application: app, roles: ['editor'])
        FactoryBot.create(:application_user, user: @target_user, application: app, roles: ['admin'])
        visit "/admin/users/#{@target_user.id}/edit"

        uncheck 'admin (1)'
        check 'editor (1)'
        fill_in 'Other role', with: 'viewer'
        fill_in 'Set new password', with: 'short'
        accept_confirm { click_button 'Save changes' }

        expect(page).to have_content('Failed to change password')
        expect(page).to have_unchecked_field('admin (1)')
        expect(page).to have_checked_field('editor (1)')
        expect(page).to have_field('Other role', with: 'viewer')
      end

      it 'confirms an email address in place' do
        email = FactoryBot.create(:email_address, user: @target_user, value: 'new@example.org',
                                                  verified: false)
        visit "/admin/users/#{@target_user.id}/edit"

        row = find('.admin-email', text: 'new@example.org')
        expect(row).to have_text('Not confirmed')
        accept_confirm { row.click_link 'Mark this email address as confirmed' }

        expect(row).to have_css('.label-success', text: 'Confirmed')
        expect(row).to have_no_text('Confirmation PIN')
        expect(email.reload).to be_verified
      end

      it 'can remove a linked Salesforce contact with the Remove link control' do
        @target_user.update_attribute(:salesforce_contact_id, 'existingContactId')

        visit "/admin/users/#{@target_user.id}/edit"
        expect(page).to have_content('existingContactId')

        accept_confirm do
          click_button 'Remove link'
        end

        expect(page).to have_current_path("/admin/users/#{@target_user.id}/edit")
        expect(page).to have_content('successfully updated')

        @target_user.reload
        expect(@target_user.salesforce_contact_id).to be_nil
      end
    end
  end
end

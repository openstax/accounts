require 'rails_helper'

module Newflow
  feature 'School name autocomplete', js: true do
    before do
      load 'db/seeds.rb'
      FactoryBot.create :school, name: 'Rice University', city: 'Houston', state: 'TX'
      FactoryBot.create :school, name: 'Rice County Community College', city: 'Lyons', state: 'KS'
    end

    scenario 'student picks a school from the suggestions' do
      visit newflow_signup_student_path

      fill_in 'signup[school]', with: 'Rice'

      expect(page).to have_css('.school-autocomplete-results li', text: 'Rice University')
      expect(page).to have_css('.school-autocomplete-results li', text: 'Houston, TX')

      find('.school-autocomplete-results li', text: 'Rice University', match: :first).click

      expect(find('[name="signup[school]"]').value).to eq 'Rice University'
      expect(find('[name="signup[school_id]"]', visible: :hidden).value).not_to be_empty
      expect(page).to have_no_css('.school-autocomplete-results li')
    end

    scenario 'student uses a school name not in the list' do
      visit newflow_signup_student_path

      fill_in 'signup[school]', with: 'Hogwarts Academy'

      expect(page).to have_css('.school-autocomplete-use-as-entered', text: 'Hogwarts Academy')

      find('.school-autocomplete-use-as-entered').click

      expect(find('[name="signup[school]"]').value).to eq 'Hogwarts Academy'
      expect(find('[name="signup[school_id]"]', visible: :hidden).value).to be_empty
    end

    scenario 'editing after picking clears the school link' do
      visit newflow_signup_student_path

      fill_in 'signup[school]', with: 'Rice'
      find('.school-autocomplete-results li', text: 'Rice University', match: :first).click
      expect(find('[name="signup[school_id]"]', visible: :hidden).value).not_to be_empty

      fill_in 'signup[school]', with: 'Rice University at'

      expect(find('[name="signup[school_id]"]', visible: :hidden).value).to be_empty
    end

    context 'with schools that match the email domain' do
      let(:rice) { School.find_by!(name: 'Rice University') }
      let(:lyons) { School.find_by!(name: 'Rice County Community College') }
      let(:school_field) { find('[name="signup[school]"]') }
      let(:school_id_field) { find('[name="signup[school_id]"]', visible: :hidden) }
      let(:prefilled_note) { I18n.t(:'school_autocomplete.prefilled') }
      let(:from_email_note) { I18n.t(:'school_autocomplete.from_email') }

      before do
        allow(Sfapi::SchoolsForDomain).to receive(:call).and_return([])
        allow(Sfapi::SchoolsForDomain).to receive(:call).with('rice.edu').and_return([rice])
        allow(Sfapi::SchoolsForDomain).to receive(:call).with('shared.edu').and_return([rice, lyons])
      end

      def enter_email(value)
        fill_in 'signup[email]', with: value
        find('[name="signup[first_name]"]').click
      end

      scenario 'a lone match is filled in and follows the email until the student edits it' do
        visit newflow_signup_student_path

        enter_email 'student@Rice.edu'
        expect(page).to have_field('signup[school]', with: 'Rice University')
        expect(page).to have_content(prefilled_note)
        expect(school_id_field.value).to eq rice.id.to_s

        enter_email 'student@gmail.com'
        expect(page).to have_field('signup[school]', with: '')
        expect(page).to have_no_content(prefilled_note)
        expect(school_id_field.value).to be_empty

        fill_in 'signup[school]', with: 'Hogwarts Academy'
        enter_email 'student@rice.edu'
        school_field.click
        expect(page).to have_field('signup[school]', with: 'Hogwarts Academy')
        expect(school_id_field.value).to be_empty
      end

      scenario 'several matches are listed, and none is filled in' do
        visit newflow_signup_student_path

        enter_email 'student@shared.edu'
        expect(page).to have_no_css('.school-autocomplete-results li')

        school_field.click
        expect(page).to have_css('.school-autocomplete-results li', count: 2)
        expect(page).to have_content(from_email_note)
        expect(school_field.value).to be_empty

        school_field.send_keys(:down, :down, :enter)
        expect(page).to have_field('signup[school]', with: lyons.name)
        expect(school_id_field.value).to eq lyons.id.to_s
        expect(page).to have_no_content(from_email_note)
      end

      scenario 'coming straight back to the field keeps the list open' do
        visit newflow_signup_student_path
        enter_email 'student@shared.edu'
        school_field.click
        expect(page).to have_css('.school-autocomplete-results li', count: 2)

        school_field.execute_script('this.blur(); this.focus();')
        sleep 0.3 # longer than the delay before a blur closes the list

        expect(page).to have_css('.school-autocomplete-results li', count: 2)
      end

      scenario 'an email already in the form is looked up on arrival' do
        visit newflow_signup_student_path(email: 'student@rice.edu')

        expect(page).to have_field('signup[school]', with: 'Rice University')
      end

      context 'on the instructor profile step' do
        let(:user) do
          FactoryBot.create(
            :user, is_newflow: true, role: User::INSTRUCTOR_ROLE, is_profile_complete: false,
            is_sheerid_unviable: true, school: nil
          )
        end

        before do
          turn_on_educator_feature_flag
          FactoryBot.create(:email_address, user: user, value: 'teacher@rice.edu', verified: true)
          mock_current_user(user.reload)
        end

        scenario 'fills in the school from their email' do
          visit educator_profile_form_path

          expect(page).to have_field('signup[school_name]', with: 'Rice University')
          expect(school_id_field.value).to eq rice.id.to_s
        end

        scenario 'a school filled in after the role is chosen unlocks the rest of the form' do
          EmailAddress.find_by!(value: 'teacher@rice.edu').update_columns(value: 'teacher@gmail.com')
          visit educator_profile_form_path

          select_educator_role('instructor')
          expect(page).to have_field('signup[school_name]', with: '')
          expect(page).to have_no_css('.how-using')

          page.execute_script(<<~JS)
            var email = document.querySelector('#signup_school_issued_email');
            email.value = 'teacher@rice.edu';
            email.dispatchEvent(new Event('change'));
          JS
          expect(page).to have_field('signup[school_name]', with: 'Rice University')
          expect(page).to have_css('.how-using')
          expect(page).to have_button('signup_form_submit_button', disabled: false)
        end

        scenario 'a school picked from the suggestions after the role is chosen unlocks the rest of the form' do
          allow(Sfapi::SchoolsForDomain).to receive(:call).with('rice.edu').and_return([rice, lyons])
          visit educator_profile_form_path

          # The list opens over the role buttons, because the page focuses the school field.
          expect(page).to have_css('.school-autocomplete-results li', count: 2)
          find('[name="signup[school_name]"]').send_keys(:escape, :tab)
          select_educator_role('instructor')
          expect(page).to have_no_css('.how-using')

          find('[name="signup[school_name]"]').click
          find('.school-autocomplete-results li', text: lyons.name).click
          expect(page).to have_css('.how-using')
          expect(page).to have_button('signup_form_submit_button', disabled: false)
        end

        scenario 'leaves a school SheerID linked alone' do
          user.update!(school: lyons)
          visit educator_profile_form_path

          expect(page).to have_field('signup[school_name]', with: '')
          expect(page).to have_no_css('[data-email-input]')
        end

        scenario 'fills in nothing while the school field is hidden' do
          user.update!(is_sheerid_unviable: false, sheerid_verification_id: 'abc')
          visit educator_profile_form_path

          expect(page).to have_css('#signup_school_name', visible: :all)
          expect(page).to have_no_css('[data-email-input]', visible: :all)
        end
      end
    end
  end
end

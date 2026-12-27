require 'rails_helper'

feature 'User updates profile', js: true do
  let(:user) { create_user('user') }

  before(:each) do
    mock_current_user(user)
    visit account_profile_path
  end

  describe 'Updating name' do
    before(:each) do
      find('#name').click
    end

    scenario 'first name' do
      fill_in 'first_name', with: 'testuser'
      screenshot!
      find('.glyphicon-ok').click
      expect(page).to have_content('testuser')
      screenshot!
    end

    # Removed tests for blank names because names are now required
    scenario 'name with spaces' do
      fill_in 'last_name', with: '  '
      find('.glyphicon-ok').click
      expect(find('.editable-error-block').text).to include (t :"javascript.name.last_name_blank")
      screenshot!
    end

  end

  describe 'Updating self-reported school' do
    before(:each) do
      FactoryBot.create :school, name: 'Rice University', city: 'Houston', state: 'TX'

      find('#self-reported-school').click
    end

    scenario 'picking a suggested school' do
      fill_in 'school_name', with: 'Rice'

      expect(page).to have_css('.school-autocomplete-results li', text: 'Rice University')

      find('.school-autocomplete-results li', text: 'Rice University', match: :first).click
      find('.glyphicon-ok').click

      expect(page).to have_css('#profile-school-field .account-profile__text', text: 'Rice University')
      screenshot!
    end

    scenario 'typing a school name not in the list' do
      fill_in 'school_name', with: 'Hogwarts Academy'

      expect(page).to have_css('.school-autocomplete-use-as-entered', text: 'Hogwarts Academy')

      find('.school-autocomplete-use-as-entered').click
      find('.glyphicon-ok').click

      expect(page).to have_css('#profile-school-field .account-profile__text', text: 'Hogwarts Academy')
      screenshot!
    end

    scenario 'reopening the editor does not duplicate the autocomplete list' do
      find('.editable-cancel').click
      find('#self-reported-school').click

      # x-editable re-parses the container on every show, so reopening alone
      # cannot duplicate anything: force the second attach directly.
      page.execute_script(
        "OxSchoolAutocomplete.attach(document.querySelector('.school-autocomplete'));"
      )

      fill_in 'school_name', with: 'Rice'

      expect(page).to have_css('.school-autocomplete-results', count: 1, visible: :all)
      expect(page).to have_css(
        '.school-autocomplete-results li', text: 'Rice University', count: 1, visible: :all
      )
      screenshot!
    end
  end

  describe 'an educator whose school is managed in Salesforce' do
    before(:each) do
      current = FactoryBot.create :school, name: 'Houston City College'
      FactoryBot.create :school, name: 'Rice University', city: 'Houston', state: 'TX'
      user.update!(
        role: :instructor, salesforce_contact_id: '003CONTACT',
        school: current, self_reported_school: current.name
      )
      stub_sfapi_adoptions(user)
      visit account_profile_path
    end

    scenario 'sees that a school change is waiting for review' do
      expect(page).to have_no_text("We're reviewing")

      find('#self-reported-school').click
      fill_in 'school_name', with: 'Rice'
      find('.school-autocomplete-results li', text: 'Rice University', match: :first).click
      find('.glyphicon-ok').click

      notice = "We're reviewing your change to Rice University. " \
               'Until we finish, the school on file for you is Houston City College.'
      expect(page).to have_text(notice)

      visit account_profile_path
      expect(page).to have_text(notice)
      screenshot!
    end
  end
end

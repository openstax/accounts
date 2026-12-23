require 'rails_helper'

feature 'Admin oauth app create and edit', js: true do
  context 'as an admin user' do
    before(:each) do
      @admin_user = create_admin_user
      visit '/'
      complete_newflow_log_in_screen('admin')
      wait_for_successful_log_in
    end

    it 'can create and edit applications' do
      visit '/oauth/applications'
      click_link 'New Application'
      fill_in 'Name', with: 'Test'
      fill_in 'Redirect URI', with: 'urn:ietf:wg:oauth:2.0:oob'
      fill_in 'Email subject prefix', with: '[Test]'
      fill_in 'Lead application source', with: 'Tutor Signup'
      fill_in 'Email from address', with: 'blah@example.com'
      click_button 'Submit'

      expect(page).to have_content("Application: Test")
      expect(page).to have_content("Tutor Signup")

      click_link 'Edit'

      fill_in 'Lead application source', with: 'App Source Blah'
      fill_in 'Roles', with: "admin\nContent Managers"

      click_button 'Submit'

      expect(page).to have_content("App Source Blah")
      expect(page).to have_css('ul.available-roles li', text: 'Content Managers')
    end
  end
end

require 'rails_helper'

# On openstax.org, Cloudfront sends only /accounts/* to Accounts; /admin is the
# CMS's own admin. A link the console builds without the request's /accounts
# prefix therefore leaves Accounts entirely.
feature 'Admin console under the /accounts path prefix', :js do
  before do
    create_admin_user
    visit '/accounts/i/login'
    complete_newflow_log_in_screen('admin', 'password')
    wait_for_successful_log_in
  end

  # Selenium reports href as an absolute URL.
  def link_path(link)
    URI(link[:href]).path
  end

  it 'keeps every header link inside /accounts' do
    visit '/accounts/admin/console'

    links = all('nav.navbar a[href]', visible: :all).reject { |link| link[:href].end_with?('#') }
    paths = links.map { |link| link_path(link) }

    expect(paths).to include('/accounts/admin/users', '/accounts/admin/console')
    expect(paths.reject { |path| path.start_with?('/accounts/') }).to be_empty
  end

  it 'links the popup console to the full console inside /accounts' do
    visit '/accounts/i/profile'
    click_link 'Popup Console'

    full_console = find('#admin_console_dialog a', text: 'Full Console')
    expect(link_path(full_console)).to eq('/accounts/admin/console')
  end
end

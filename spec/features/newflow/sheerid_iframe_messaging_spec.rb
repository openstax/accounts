require 'rails_helper'

# Drives `newflow/sheerid_iframe.js` with synthetic message events, so nothing
# depends on SheerID's live form. The iframe is pointed at a same-origin page,
# which lets the spec see what the script posts into it.
feature 'SheerID iframe messaging', js: true do
  let(:origin) { Settings::SheerId.origin }
  let(:email_value) { Faker::Internet.unique.email(domain: 'rice.edu') }
  let(:uid) { find('#sheerid-iframe')[:'data-sheerid-uid'] }

  before do
    turn_on_educator_feature_flag
    allow(Settings::SheerId).to receive(:verification_url).and_return('/robots.txt')

    create_newflow_user(email_value, 'password', nil, nil, 'instructor')
      .update!(is_profile_complete: false)
    newflow_log_in_user(email_value)
    wait_for_successful_log_in
    visit(educator_sheerid_form_path)

    within_frame('sheerid-iframe') { expect(page).to have_content('robotstxt.org') }
  end

  # Posts `data` to the parent window as if it came from `source`.
  def receive_message(data, source: :frame, from: origin)
    page.execute_script(<<~JS, data, from, source.to_s)
      var frame = document.getElementById('sheerid-iframe');
      window.dispatchEvent(new MessageEvent('message', {
        data: arguments[0],
        origin: arguments[1],
        source: arguments[2] === 'frame' ? frame.contentWindow : window
      }));
    JS
  end

  def hook(name, extra = {})
    { verificationIframeUid: uid, action: { type: 'hook', hook: { name: name, data: extra } } }
  end

  def frame_style(property)
    page.evaluate_script("document.getElementById('sheerid-iframe').style.#{property}")
  end

  def record_posts_to_frame
    page.execute_script(<<~JS)
      var target = document.getElementById('sheerid-iframe').contentWindow;
      target.__posts = [];
      target.postMessage = function (message, targetOrigin) {
        target.__posts.push({ message: message, targetOrigin: targetOrigin });
      };
    JS
  end

  def posts_to_frame
    page.evaluate_script('document.getElementById("sheerid-iframe").contentWindow.__posts')
  end

  describe 'height' do
    it 'applies a height reported with our iframe uid and drops the CSS floor' do
      receive_message({ action: { type: 'updateHeight', height: 900 }, verificationIframeUid: uid })

      expect(frame_style('height')).to eq '900px'
      expect(frame_style('minHeight')).to eq '0px'
    end

    it 'applies the bare message SheerID also sends' do
      receive_message({ action: 'updateHeight', height: 640 })

      expect(frame_style('height')).to eq '640px'
    end

    it 'ignores a message carrying another uid' do
      receive_message({ action: { type: 'updateHeight', height: 900 }, verificationIframeUid: 'someone-else' })

      expect(frame_style('height')).to eq ''
    end

    it 'ignores a message from another window on the SheerID origin' do
      receive_message({ action: 'updateHeight', height: 900 }, source: :other)

      expect(frame_style('height')).to eq ''
    end

    it 'ignores a message from our frame that claims a different origin' do
      receive_message({ action: 'updateHeight', height: 900 }, from: 'https://evil.example')

      expect(frame_style('height')).to eq ''
    end
  end

  describe 'prefill' do
    before { record_posts_to_frame }

    it 'sends the focus styles, then the name and verified email, when the form is ready' do
      receive_message(hook('ON_VERIFICATION_READY'))

      posts = posts_to_frame
      expect(posts.map { |post| post['targetOrigin'] }.uniq).to eq [origin]
      expect(posts.map { |post| post['message']['action'] }).to eq %w[setOptions setViewModel]
      expect(posts.last['message']['viewModel']['email']).to eq email_value
    end

    it 'sends nothing for a hook carrying another uid' do
      receive_message(hook('ON_VERIFICATION_READY').merge(verificationIframeUid: 'someone-else'))

      expect(posts_to_frame).to be_empty
    end

    it 'sends nothing when the hook comes from another window' do
      receive_message(hook('ON_VERIFICATION_READY'), source: :other)

      expect(posts_to_frame).to be_empty
    end
  end

  describe 'success redirect' do
    let(:verification_id) { SecureRandom.hex(12) }
    let(:profile_path) { educator_profile_form_path }

    def set_success_path(path)
      page.execute_script(
        "document.getElementById('sheerid-iframe').setAttribute('data-sheerid-success-path', arguments[0])",
        path
      )
    end

    it 'goes to step 4 and carries the verification id' do
      receive_message(hook('ON_VERIFICATION_SUCCESS', verificationId: verification_id))

      expect(page).to have_current_path("#{profile_path}?verificationid=#{verification_id}")
      expect(current_user_record.sheerid_verification_id).to eq verification_id
    end

    it 'goes to step 4 without an id when SheerID sends none' do
      receive_message(hook('ON_VERIFICATION_SUCCESS'))

      expect(page).to have_current_path(profile_path)
    end

    it 'drops an id that is not plain alphanumerics rather than putting it in the URL' do
      receive_message(hook('ON_VERIFICATION_SUCCESS', verificationId: 'abc&r=//evil.example'))

      expect(page).to have_current_path(profile_path)
    end

    # A navigation that wrongly happens would leave this page, so the follow-up
    # success message below could not be delivered and the example would fail.
    it 'ignores a success hook from another window' do
      receive_message(hook('ON_VERIFICATION_SUCCESS', verificationId: 'fromsomeoneelse'), source: :other)
      receive_message(hook('ON_VERIFICATION_SUCCESS', verificationId: verification_id))

      expect(page).to have_current_path("#{profile_path}?verificationid=#{verification_id}")
    end

    it 'refuses a success path that leaves the site' do
      ['//evil.example/x', 'javascript:alert(1)', 'https://evil.example/'].each do |bad_path|
        set_success_path(bad_path)
        receive_message(hook('ON_VERIFICATION_SUCCESS', verificationId: 'shouldnotuse'))
      end

      set_success_path(profile_path)
      receive_message(hook('ON_VERIFICATION_SUCCESS', verificationId: verification_id))

      expect(page).to have_current_path("#{profile_path}?verificationid=#{verification_id}")
    end

    def current_user_record
      User.joins(:email_addresses).find_by!(contact_infos: { value: email_value })
    end
  end
end

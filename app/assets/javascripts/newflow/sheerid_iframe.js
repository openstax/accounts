// Sizes the SheerID verification iframe to its own content.
//
// SheerID's form posts its height to the parent window, and their install
// library's whole contribution is to listen for that and set style.height.
// We do the same in a dozen lines instead of loading their ES-module bundle
// from a CDN into the origin that handles passwords -- their script would also
// copy every query param on this page into the third-party URL, which is not
// something we want for `r`, `sp` or `client_id`.
//
// Only a program verification URL (services.sheerid.com/verify/<id>/) reports a
// height; a hosted offers.sheerid.com page never does. When nothing arrives the
// iframe keeps the CSS floor, which is why that floor has to stay generous.
(function () {
  'use strict';

  var frame = document.getElementById('sheerid-iframe');
  if (!frame) { return; }

  var uid = frame.getAttribute('data-sheerid-uid');
  var origin = frame.getAttribute('data-sheerid-origin');
  if (!origin) { return; }

  // One leading slash, not two: `/i/signup/...` stays here, `//evil.com` and
  // `javascript:...` do not. Anchored both ends so nothing rides along after
  // a valid-looking prefix. See `goToNextStep`.
  var SAME_ORIGIN_PATH = /^\/(?!\/)[\w\-./?=&%~+#]*$/;

  // Matches the alphanumeric ids SheerID issues (24 hex characters today).
  // Anything else is dropped rather than put in a URL.
  var VERIFICATION_ID = /^[0-9A-Za-z]{8,64}$/;

  // Origin alone is not enough: any other window or sibling frame on
  // services.sheerid.com shares it. Only our own iframe's window may drive us.
  function fromOurFrame(event) {
    return event.origin === origin && event.source === frame.contentWindow;
  }

  function applyHeight(height) {
    var pixels = parseInt(height, 10);
    if (!pixels || pixels < 0) { return; }

    frame.scrolling = 'no';
    // The floor outranks an inline height, so it has to go once we know the
    // real one -- otherwise every form shorter than the floor keeps the gap.
    frame.style.minHeight = '0';
    frame.style.height = pixels + 'px';
  }

  // A program verification URL ignores prefill query params -- it takes them
  // over postMessage instead, which is what SheerID's own library does. The
  // values ride on data attributes so this file stays free of user data.
  function sendViewModel() {
    var viewModel = {};
    var fields = { firstName: 'first-name', lastName: 'last-name', email: 'email' };
    var any = false;

    for (var key in fields) {
      if (!Object.prototype.hasOwnProperty.call(fields, key)) { continue; }
      var value = frame.getAttribute('data-sheerid-' + fields[key]);
      if (value) { viewModel[key] = value; any = true; }
    }
    if (!any || !frame.contentWindow) { return; }

    frame.contentWindow.postMessage({ action: 'setViewModel', viewModel: viewModel }, origin);
  }

  window.addEventListener('message', function (event) {
    if (!fromOurFrame(event)) { return; }

    var data = event.data;
    if (!data || typeof data !== 'object') { return; }

    // Two shapes come off the same form: a nested one carrying the uid we
    // minted, and a bare {action: 'updateHeight', height: n} with no uid. The
    // second carries no uid, which is why the sender window is checked above.
    var action = data.action;

    if (action && action.type === 'updateHeight') {
      if (!uid || data.verificationIframeUid === uid) { applyHeight(action.height); }
    } else if (action === 'updateHeight') {
      applyHeight(data.height);
    }
  });

  // Where to send the user once SheerID says they are verified. Their program
  // can be configured to redirect instead, but that is a single URL for a
  // program shared by every environment, so it cannot send dev, staging and
  // production to their own step 4. Driving it from the hook keeps it right
  // everywhere and needs no dashboard change.
  function goToNextStep(verificationId) {
    var path = frame.getAttribute('data-sheerid-success-path');
    if (!path) { return; }

    // Today this attribute is a Rails route helper, so the guard never fires.
    // It is here because `location.assign` is a navigation sink and will run a
    // `javascript:` URL or leave the origin for a protocol-relative one -- the
    // day someone makes this path dynamic, that should fail closed rather than
    // become an open redirect. `SAME_ORIGIN_PATH` allows exactly the rooted,
    // same-origin paths this is ever meant to send, and reassigning the match
    // is what lets CodeQL see the guard (it does not follow a `charAt` test,
    // and reports js/xss-through-dom on the unguarded sink).
    var safePath = SAME_ORIGIN_PATH.exec(path);
    if (!safePath) { return; }

    // Step 4 attaches the verification to the signed-in user from the
    // `verificationid` param. Without it an educator who changed the prefilled
    // email in the form could not be matched by the webhook. It goes in a GET
    // form field, so the id is never part of the string handed to the
    // navigation.
    var safeId = typeof verificationId === 'string' ? VERIFICATION_ID.exec(verificationId) : null;
    var form = document.createElement('form');
    form.method = 'GET';
    form.action = safePath[0];

    if (safeId) {
      var field = document.createElement('input');
      field.type = 'hidden';
      field.name = 'verificationid';
      field.value = safeId[0];
      form.appendChild(field);
    }

    document.body.appendChild(form);
    form.submit();
  }

  // ON_VERIFICATION_READY is the form telling us it will accept input; prefill
  // before that lands is dropped. `load` alone is too early.
  window.addEventListener('message', function (event) {
    if (!fromOurFrame(event)) { return; }

    var data = event.data;
    if (!data || typeof data !== 'object') { return; }
    if (uid && data.verificationIframeUid !== uid) { return; }

    var action = data.action;
    if (!action || action.type !== 'hook' || !action.hook) { return; }

    if (action.hook.name === 'ON_VERIFICATION_READY') {
      sendViewModel();
    } else if (action.hook.name === 'ON_VERIFICATION_SUCCESS') {
      goToNextStep(action.hook.data && action.hook.data.verificationId);
    }
  });
})();

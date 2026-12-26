// Disables a button for data-cooldown-seconds, counting down in its label.
// Works from a deadline because background tabs throttle timers.
$(document).ready(function() {
  $('button[data-cooldown-seconds]').each(function() {
    const button = this;
    const readyLabel = button.textContent;
    const deadline = Date.now() + Number(button.dataset.cooldownSeconds) * 1000;
    let timer;

    function update() {
      const seconds = Math.ceil((deadline - Date.now()) / 1000);

      button.disabled = seconds > 0;
      button.textContent = seconds > 0 ?
        button.dataset.cooldownLabel.replace('{seconds}', seconds) : readyLabel;
      if (seconds <= 0) {
        clearInterval(timer);
      }
    }

    timer = setInterval(update, 1000);
    update();
  });
});

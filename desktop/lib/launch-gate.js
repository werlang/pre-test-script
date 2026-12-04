'use strict';

/**
 * Synchronous launch admission. begin() must run before the first await in the
 * IPC path; it closes the two-token race while the helper lock is acquired.
 */
function createLaunchGate() {
  let inFlight = false;
  let active = false;

  return {
    begin() {
      if (inFlight || active) {
        return false;
      }
      inFlight = true;
      return true;
    },
    activate() {
      active = true;
      inFlight = false;
    },
    finish() {
      active = false;
      inFlight = false;
    },
    fail() {
      inFlight = false;
    },
    get inFlight() {
      return inFlight;
    },
    get active() {
      return active;
    }
  };
}

module.exports = { createLaunchGate };

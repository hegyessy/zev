// <pass-key>: creates or uses a passkey when the form inside it is submitted.
//
// Passkeys (WebAuthn) can only be reached from JavaScript. This element is the
// whole of that JavaScript: it asks the browser for the passkey, puts the
// answer into a hidden field, and lets the form submit as usual. The server
// issues the options and checks the answer.
//
// Headless: no shadow DOM, no styles, no markup of its own.
//
//   <pass-key mode="create" options='{"challenge":"…","rp":{…},"user":{…},…}'>
//     <form method="post" action="/passkeys">
//       <input type="hidden" name="credential">
//       <input name="name" required>
//       <output data-pass-key-status></output>
//       <button>Create a passkey</button>
//     </form>
//   </pass-key>
//
// Attributes
//   mode      "create" to make a new passkey, "get" to sign in with one.
//   options   The server's options as JSON: PublicKeyCredentialCreationOptions
//             or PublicKeyCredentialRequestOptions in their JSON form, with
//             binary values as unpadded base64url text.
//   busy      Set by the element while the browser's passkey dialog is open.
//
// Light DOM
//   input[name="credential"]   Receives JSON.stringify(credential.toJSON()).
//   input[name="name"]         Optional, for "create": its value becomes the
//                              account name shown in the passkey picker.
//   [data-pass-key-status]     Optional: receives a short message when the
//                              ceremony does not finish. Whatever text it
//                              holds at first is cleared once the element is
//                              running, so put your "needs JavaScript" note
//                              there.
//
// Events
//   pass-key-error   Bubbles. detail: { name, message } from the browser's
//                    error, such as NotAllowedError when the person cancels.
//
// Without JavaScript the form submits with an empty credential field and the
// server refuses it.

const bytes = (text) => {
  const base64 = text.replace(/-/g, "+").replace(/_/g, "/");
  return Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
};
const text = (buffer) =>
  btoa(String.fromCharCode(...new Uint8Array(buffer))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

// Older browsers lack parse…FromJSON and toJSON; these do the same job.
const creation = (json) =>
  PublicKeyCredential.parseCreationOptionsFromJSON?.(json) ?? {
    ...json,
    challenge: bytes(json.challenge),
    user: { ...json.user, id: bytes(json.user.id) },
    excludeCredentials: (json.excludeCredentials ?? []).map((c) => ({ ...c, id: bytes(c.id) })),
  };
const request = (json) =>
  PublicKeyCredential.parseRequestOptionsFromJSON?.(json) ?? {
    ...json,
    challenge: bytes(json.challenge),
    allowCredentials: (json.allowCredentials ?? []).map((c) => ({ ...c, id: bytes(c.id) })),
  };
const answer = (credential) => {
  if (typeof credential.toJSON === "function") return credential.toJSON();
  const response = {};
  for (const key of ["clientDataJSON", "attestationObject", "authenticatorData", "signature", "userHandle"]) {
    if (credential.response[key]) response[key] = text(credential.response[key]);
  }
  return { id: credential.id, rawId: text(credential.rawId), type: credential.type, response };
};

class PassKey extends HTMLElement {
  #ready = null;
  #submit = (event) => {
    // Only the synchronous requestSubmit below can release an answer.
    if (this.#ready === event.target) {
      this.#ready = null;
      return;
    }
    this.#run(event);
  };

  connectedCallback() {
    this.addEventListener("submit", this.#submit, true);
    this.#say(window.PublicKeyCredential ? "" : "This browser does not support passkeys.");
  }

  disconnectedCallback() {
    this.removeEventListener("submit", this.#submit, true);
  }

  async #run(event) {
    const form = event.target;
    const field = form.elements.credential;
    if (!field) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (this.hasAttribute("busy")) return;
    // History restoration may have filled this field with an old answer.
    field.value = "";
    if (!window.PublicKeyCredential) return this.#fail({ name: "NotSupportedError", message: "" });

    this.#say("");
    this.toggleAttribute("busy", true);
    try {
      const json = JSON.parse(this.getAttribute("options"));
      let credential;
      if (this.getAttribute("mode") === "create") {
        const name = form.elements.name?.value.trim();
        if (name) json.user = { ...json.user, name, displayName: name };
        credential = await navigator.credentials.create({ publicKey: creation(json) });
      } else {
        credential = await navigator.credentials.get({ publicKey: request(json) });
      }
      // A credential promise may resolve before the initial submit unwinds.
      await new Promise((resolve) => setTimeout(resolve, 0));
      if (!this.contains(form) || !this.isConnected || field.form !== form) return;
      field.value = JSON.stringify(answer(credential));
      this.#ready = form;
      HTMLFormElement.prototype.requestSubmit.call(form, event.submitter ?? undefined);
    } catch (error) {
      this.#fail(error);
    } finally {
      this.#ready = null;
      this.toggleAttribute("busy", false);
    }
  }

  #fail(error) {
    const messages = {
      NotSupportedError: "This browser does not support passkeys.",
      InvalidStateError: "This device already has a passkey for this account.",
      NotAllowedError: "Cancelled or timed out. Try again when you are ready.",
    };
    this.#say(messages[error.name] ?? "The passkey could not be used. Try again.");
    this.dispatchEvent(new CustomEvent("pass-key-error", {
      bubbles: true,
      detail: { name: error.name, message: error.message },
    }));
  }

  #say(message) {
    const status = this.querySelector("[data-pass-key-status]");
    if (status) status.textContent = message;
  }
}

if (!customElements.get("pass-key")) customElements.define("pass-key", PassKey);

# Security

Please report security problems privately through GitHub's **"Report a vulnerability"** button on this repository's Security tab, not in a public issue. Include the Aere version (Aere › About), iOS version and steps to reproduce.

Aere's keyboard is built to keep text and audio on the device. The one exception is dictation cleanup with your own API key, which is off by default: then the dictated text goes to the provider you chose. Anything that makes it send audio at all, or text in any other case, exposes the API key, bypasses the private-field rules (password, code and card fields, Incognito), or reads the microphone outside a dictation is in scope. WebKit and iOS bugs go to Apple (https://security.apple.com).

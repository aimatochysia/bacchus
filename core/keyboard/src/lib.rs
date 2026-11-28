// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

//! Built-in keyboard logic.
//!
//! The UI (Flutter) only draws the keys returned by [`Keyboard::rows`] and
//! reports which key was pressed. All text handling happens here. For secret
//! fields the typed text stays in a [`SecureBuffer`] in Rust; the UI only
//! learns its length so it can draw dots.

use zeroize::Zeroizing;

/// A key on the on-screen keyboard.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Key {
    Char(char),
    Shift,
    Backspace,
    Space,
    Enter,
    /// Switch between letters and symbols.
    ToggleSymbols,
}

impl Key {
    /// Label the UI should draw for this key.
    pub fn label(&self, shift: Shift) -> String {
        match self {
            Key::Char(c) if shift != Shift::Off => c.to_uppercase().collect(),
            Key::Char(c) => c.to_string(),
            Key::Shift => "⇧".into(),
            Key::Backspace => "⌫".into(),
            Key::Space => "space".into(),
            Key::Enter => "⏎".into(),
            Key::ToggleSymbols => "?123".into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layer {
    Letters,
    Symbols,
    /// Digits only, for PIN entry.
    Pin,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Shift {
    Off,
    /// Next letter only.
    Once,
    Caps,
}

/// What the host should do after a key press.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    /// Insert this text at the cursor (normal fields only).
    Insert(String),
    DeleteBackward,
    Submit,
    /// Only the keyboard's own state changed (shift, layer); redraw it.
    Redraw,
    /// Secret field changed; redraw with this many dots. The text stays in Rust.
    SecretLen(usize),
}

/// Text typed into a secret field. Wiped from memory when dropped or cleared.
#[derive(Default)]
pub struct SecureBuffer(Zeroizing<String>);

impl SecureBuffer {
    pub fn len(&self) -> usize {
        self.0.chars().count()
    }
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
    /// Rust-side consumers (the vault) read the secret here.
    pub fn expose(&self) -> &str {
        &self.0
    }
    pub fn clear(&mut self) {
        self.0 = Zeroizing::new(String::new());
    }
}

const LETTER_ROWS: [&str; 3] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"];
const SYMBOL_ROWS: [&str; 3] = ["1234567890", "@#$%&-+()/", "*\"':;!?,."];
const PIN_ROWS: [&str; 4] = ["123", "456", "789", "0"];

/// Keyboard state for one focused field.
pub struct Keyboard {
    layer: Layer,
    shift: Shift,
    secret: Option<SecureBuffer>,
}

impl Keyboard {
    /// Keyboard for a normal text field.
    pub fn text() -> Self {
        Keyboard {
            layer: Layer::Letters,
            shift: Shift::Once,
            secret: None,
        }
    }

    /// Keyboard for a password field: typed text is kept in Rust.
    pub fn secret() -> Self {
        Keyboard {
            layer: Layer::Letters,
            shift: Shift::Off,
            secret: Some(SecureBuffer::default()),
        }
    }

    /// Digits-only keyboard for a PIN; typed digits are kept in Rust.
    pub fn pin() -> Self {
        Keyboard {
            layer: Layer::Pin,
            shift: Shift::Off,
            secret: Some(SecureBuffer::default()),
        }
    }

    pub fn layer(&self) -> Layer {
        self.layer
    }

    pub fn shift(&self) -> Shift {
        self.shift
    }

    pub fn secret_buffer(&self) -> Option<&SecureBuffer> {
        self.secret.as_ref()
    }

    /// Takes the secret out (e.g. to unlock the vault), leaving an empty buffer.
    pub fn take_secret(&mut self) -> Option<SecureBuffer> {
        self.secret.as_mut().map(std::mem::take)
    }

    /// Rows of keys to draw for the current state.
    pub fn rows(&self) -> Vec<Vec<Key>> {
        let chars = |rows: &[&str]| -> Vec<Vec<Key>> {
            rows.iter()
                .map(|r| r.chars().map(Key::Char).collect())
                .collect()
        };
        match self.layer {
            Layer::Pin => {
                let mut rows = chars(&PIN_ROWS);
                rows.last_mut()
                    .unwrap()
                    .extend([Key::Backspace, Key::Enter]);
                rows
            }
            Layer::Letters | Layer::Symbols => {
                let src = if self.layer == Layer::Letters {
                    &LETTER_ROWS
                } else {
                    &SYMBOL_ROWS
                };
                let mut rows = chars(src);
                rows[2].insert(0, Key::Shift);
                rows[2].push(Key::Backspace);
                rows.push(vec![
                    Key::ToggleSymbols,
                    Key::Char(','),
                    Key::Space,
                    Key::Char('.'),
                    Key::Enter,
                ]);
                rows
            }
        }
    }

    /// Handles a key press.
    pub fn press(&mut self, key: &Key) -> Action {
        match key {
            Key::Shift => {
                self.shift = match self.shift {
                    Shift::Off => Shift::Once,
                    Shift::Once => Shift::Caps,
                    Shift::Caps => Shift::Off,
                };
                Action::Redraw
            }
            Key::ToggleSymbols => {
                self.layer = match self.layer {
                    Layer::Letters => Layer::Symbols,
                    Layer::Symbols => Layer::Letters,
                    Layer::Pin => Layer::Pin,
                };
                Action::Redraw
            }
            Key::Enter => Action::Submit,
            Key::Backspace => match &mut self.secret {
                Some(buf) => {
                    let mut s = Zeroizing::new(buf.expose().to_string());
                    s.pop();
                    buf.0 = s;
                    Action::SecretLen(buf.len())
                }
                None => Action::DeleteBackward,
            },
            Key::Space => self.emit(' '),
            Key::Char(c) => {
                if self.layer == Layer::Pin && !c.is_ascii_digit() {
                    return Action::Redraw;
                }
                let c = if self.shift != Shift::Off {
                    c.to_ascii_uppercase()
                } else {
                    *c
                };
                if self.shift == Shift::Once {
                    self.shift = Shift::Off;
                }
                self.emit(c)
            }
        }
    }

    fn emit(&mut self, c: char) -> Action {
        match &mut self.secret {
            Some(buf) => {
                buf.0.push(c);
                Action::SecretLen(buf.len())
            }
            None => Action::Insert(c.to_string()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_field_auto_capitalizes_first_letter() {
        let mut k = Keyboard::text();
        assert_eq!(k.press(&Key::Char('h')), Action::Insert("H".into()));
        assert_eq!(k.press(&Key::Char('i')), Action::Insert("i".into()));
        assert_eq!(k.press(&Key::Backspace), Action::DeleteBackward);
    }

    #[test]
    fn shift_cycles_once_caps_off() {
        let mut k = Keyboard::secret();
        k.press(&Key::Shift);
        assert_eq!(k.shift(), Shift::Once);
        k.press(&Key::Shift);
        assert_eq!(k.shift(), Shift::Caps);
        k.press(&Key::Char('a'));
        k.press(&Key::Char('b'));
        assert_eq!(k.secret_buffer().unwrap().expose(), "AB");
        k.press(&Key::Shift);
        assert_eq!(k.shift(), Shift::Off);
    }

    #[test]
    fn secret_never_leaves_as_text() {
        let mut k = Keyboard::secret();
        for c in "pw1".chars() {
            assert!(matches!(k.press(&Key::Char(c)), Action::SecretLen(_)));
        }
        assert_eq!(k.press(&Key::Backspace), Action::SecretLen(2));
        let s = k.take_secret().unwrap();
        assert_eq!(s.expose(), "pw");
        assert!(k.secret_buffer().unwrap().is_empty());
    }

    #[test]
    fn pin_accepts_digits_only() {
        let mut k = Keyboard::pin();
        k.press(&Key::Char('1'));
        k.press(&Key::Char('x'));
        k.press(&Key::Char('2'));
        assert_eq!(k.secret_buffer().unwrap().expose(), "12");
        assert_eq!(k.press(&Key::ToggleSymbols), Action::Redraw);
        assert_eq!(k.layer(), Layer::Pin);
    }

    #[test]
    fn layouts_have_expected_shape() {
        let mut k = Keyboard::text();
        assert_eq!(k.rows().len(), 4);
        assert_eq!(k.rows()[0].len(), 10);
        k.press(&Key::ToggleSymbols);
        assert_eq!(k.rows()[0][0], Key::Char('1'));
        assert_eq!(Keyboard::pin().rows().len(), 4);
    }
}

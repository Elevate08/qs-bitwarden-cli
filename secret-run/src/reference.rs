//! `bw://<item>/<field>`: an item by id or exact name, and one of its fields.
//! The item is everything up to the last `/`, so a name may hold slashes; a
//! field never does. The vault helper checks the same rules
//! (vault/src/store.rs `RefField`, vault/src/secret_socket.rs).

pub const SCHEME: &str = "bw://";
/// The longest item name or id, in characters.
pub const MAX_ITEM: usize = 256;
/// The longest custom-field name, in characters.
pub const MAX_CUSTOM_NAME: usize = 128;
/// References in one request.
pub const MAX_REFS: usize = 32;

/// The fields a reference may name, besides `custom:<name>`.
pub const FIELDS: &[&str] = &["password", "username", "totp", "notes", "number", "code"];

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Reference {
    pub item: String,
    pub field: String,
}

impl Reference {
    pub fn parse(text: &str) -> Result<Self, String> {
        let rest = text
            .strip_prefix(SCHEME)
            .ok_or_else(|| "a reference starts with bw://".to_owned())?;
        let (item, field) = rest
            .rsplit_once('/')
            .ok_or_else(|| "a reference is bw://<item>/<field>".to_owned())?;
        if item.is_empty() || item.chars().count() > MAX_ITEM || item.chars().any(char::is_control)
        {
            return Err(format!(
                "the item must be 1 to {MAX_ITEM} characters with no control characters"
            ));
        }
        if !is_field(field) {
            return Err(format!(
                "unknown field {:?}: use {} or custom:<name>",
                field,
                FIELDS.join(", ")
            ));
        }
        Ok(Self {
            item: item.to_owned(),
            field: field.to_owned(),
        })
    }

    /// For messages: control characters written out.
    pub fn shown(&self) -> String {
        format!("{SCHEME}{}/{}", self.item, self.field)
            .escape_debug()
            .to_string()
    }
}

fn is_field(field: &str) -> bool {
    if FIELDS.contains(&field) {
        return true;
    }
    field.strip_prefix("custom:").is_some_and(|name| {
        !name.is_empty()
            && name.chars().count() <= MAX_CUSTOM_NAME
            && !name.chars().any(char::is_control)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_item_runs_to_the_last_slash() {
        let parsed = Reference::parse("bw://Work/Databases/prod/password").unwrap();
        assert_eq!(
            (parsed.item.as_str(), parsed.field.as_str()),
            ("Work/Databases/prod", "password")
        );
        let custom = Reference::parse("bw://9f3c/custom:API KEY").unwrap();
        assert_eq!(custom.field, "custom:API KEY");
        for bad in [
            "bw://",
            "bw://Bank",
            "bw:///password",
            "bw://Bank/",
            "bw://Bank/Password",
            "bw://Bank/custom:",
            "bw://Bank/password/",
            "bw://Ba\nnk/password",
            "op://Bank/password",
        ] {
            assert!(Reference::parse(bad).is_err(), "{bad:?}");
        }
        let long = format!("bw://{}/password", "x".repeat(MAX_ITEM + 1));
        assert!(Reference::parse(&long).is_err());
    }
}

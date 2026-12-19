## Deferred from: code review (2026-12-19)

- BankNoticeIntent `@Parameter var text: String` is required: if an automation passes empty / non-text input, Shortcuts may stop and ask for "Nội dung" instead of silently skipping. Unverified (maybe-false); settle by running the Message automation on a real device with an empty or image-only SMS.

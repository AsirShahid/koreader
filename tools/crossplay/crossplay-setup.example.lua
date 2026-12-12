-- crossplay-setup.lua: put a copy in KOReader's data folder (on PocketBook: applications/koreader/).
-- On its next start KOReader's CrossPlay plugin merges it into the real settings, then deletes it.
-- Every section is optional. Never commit a filled-in copy: it holds your sync login.
return {
    kosync = {
        custom_server = "https://sync.example.org",
        username = "you",
        userkey = "md5-of-your-password",  -- what KOSync sends as x-auth-key
        auto_sync = true,
        checksum_method = 0,    -- 0 binary (file hash), 1 file name
        sync_forward = 2,       -- 1 ask, 2 silent, 3 never
        sync_backward = 1,
        send_metadata = true,
    },
    opds_servers = {
        { title = "My library", url = "https://sync.example.org/opds", username = "you", password = "..." },
    },
    reader_settings = {
        wifi_enable_action = "turn_on",
        home_dir = "/mnt/ext1/Books",
        full_refresh_count = 20,
        footnote_link_in_popup = true,
    },
    folder_shortcuts = {
        ["/mnt/ext1/Books"] = { text = "Books" },
        ["/mnt/ext1/News"] = { text = "News" },
    },
    news = {
        dir = "/mnt/ext1/News/",
        feeds = {
            { "https://xkcd.com/atom.xml", limit = 4, include_images = true, comment = "xkcd" },
        },
    },
    crossplay = {
        books_dir = "/mnt/ext1/Books",
        scope = "all",          -- "all" or "shelf"
        originals = true,
        on_wifi = "ask",        -- "ask", "download" or "off"
        on_wifi_news = true,
    },
}

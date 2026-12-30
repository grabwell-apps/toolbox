import Foundation

/// Just enough YAML to show front matter as a table: `key: value`, nested keys by indentation and `- item`
/// lists. Anything it doesn't understand makes it give up (the caller then shows the front matter as code).
public enum SimpleYAML {
    public indirect enum Node: Equatable {
        case scalar(String)
        case map([(String, Node)])
        case list([Node])

        public static func == (a: Node, b: Node) -> Bool {
            switch (a, b) {
            case let (.scalar(x), .scalar(y)): return x == y
            case let (.list(x), .list(y)): return x == y
            case let (.map(x), .map(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            default: return false
            }
        }
    }

    public static func parse(_ text: String) -> Node? {
        let lines = text.components(separatedBy: "\n").filter { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("#")
        }
        guard !lines.isEmpty else { return nil }
        var i = 0
        let n = block(lines, &i, indent: indentOf(lines[0]))
        return i == lines.count ? n : nil
    }

    static func indentOf(_ l: String) -> Int { l.prefix { $0 == " " }.count }

    static func scalar(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'")) { t = String(t.dropFirst().dropLast()) }
        return t
    }

    static func block(_ lines: [String], _ i: inout Int, indent: Int) -> Node? {
        guard i < lines.count else { return nil }
        let first = lines[i].trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("- ") || first == "-" {
            var items: [Node] = []
            while i < lines.count && indentOf(lines[i]) == indent {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix("-") else { return nil }
                let rest = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                i += 1
                if rest.isEmpty {
                    guard i < lines.count, indentOf(lines[i]) > indent, let child = block(lines, &i, indent: indentOf(lines[i])) else { return nil }
                    items.append(child)
                } else if let colon = rest.range(of: ": "), !rest.hasPrefix("\"") {
                    // "- key: value" starts a map inside the list.
                    var pairs: [(String, Node)] = [(String(rest[..<colon.lowerBound]), .scalar(scalar(String(rest[colon.upperBound...]))))]
                    if i < lines.count, indentOf(lines[i]) > indent, case .map(let more)? = block(lines, &i, indent: indentOf(lines[i])) { pairs += more }
                    items.append(.map(pairs))
                } else {
                    items.append(.scalar(scalar(rest)))
                }
            }
            return .list(items)
        }
        var pairs: [(String, Node)] = []
        while i < lines.count && indentOf(lines[i]) == indent {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            guard let colon = t.firstIndex(of: ":") else { return nil }
            let key = scalar(String(t[..<colon]))
            let value = String(t[t.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            i += 1
            if value.isEmpty || value == "|" || value == ">" || value == "|-" || value == ">-" {
                if i < lines.count && indentOf(lines[i]) > indent {
                    if value.isEmpty, let child = block(lines, &i, indent: indentOf(lines[i])) { pairs.append((key, child)); continue }
                    // A text block: its lines joined.
                    var text: [String] = []
                    while i < lines.count && indentOf(lines[i]) > indent { text.append(lines[i].trimmingCharacters(in: .whitespaces)); i += 1 }
                    pairs.append((key, .scalar(text.joined(separator: value.hasPrefix("|") ? "\n" : " "))))
                } else { pairs.append((key, .scalar(""))) }
            } else if value.hasPrefix("[") && value.hasSuffix("]") {
                let inner = value.dropFirst().dropLast()
                pairs.append((key, .list(inner.split(separator: ",").map { .scalar(scalar(String($0))) })))
            } else {
                pairs.append((key, .scalar(scalar(value))))
            }
        }
        if i < lines.count && indentOf(lines[i]) > indent { return nil }
        return .map(pairs)
    }

    public static func html(_ n: Node) -> String {
        switch n {
        case .scalar(let s): return HTML.escape(s).replacingOccurrences(of: "\n", with: "<br>")
        case .list(let items): return "<ul>" + items.map { "<li>\(html($0))</li>" }.joined() + "</ul>"
        case .map(let pairs): return "<table>" + pairs.map { "<tr><th>\(HTML.escape($0.0))</th><td>\(html($0.1))</td></tr>" }.joined() + "</table>"
        }
    }
}

/// Emoji shortcodes (`:smile:`) shown as the emoji itself. The common ones; unknown codes stay as typed.
public enum Emoji {
    public static let table: [String: String] = {
        let list = """
        smile 😄 smiley 😃 grin 😁 laughing 😆 joy 😂 rofl 🤣 wink 😉 blush 😊 innocent 😇 heart_eyes 😍 kissing_heart 😘 yum 😋 \
        stuck_out_tongue 😛 sunglasses 😎 smirk 😏 neutral_face 😐 expressionless 😑 unamused 😒 roll_eyes 🙄 thinking 🤔 \
        flushed 😳 disappointed 😞 worried 😟 angry 😠 rage 😡 cry 😢 sob 😭 scream 😱 confused 😕 slightly_smiling_face 🙂 \
        upside_down_face 🙃 sleeping 😴 mask 😷 nerd_face 🤓 partying_face 🥳 star_struck 🤩 exploding_head 🤯 cold_sweat 😰 \
        sweat_smile 😅 relieved 😌 hugs 🤗 shushing_face 🤫 zipper_mouth_face 🤐 skull 💀 ghost 👻 alien 👽 robot 🤖 poop 💩 \
        thumbsup 👍 +1 👍 thumbsdown 👎 -1 👎 ok_hand 👌 clap 👏 wave 👋 raised_hands 🙌 pray 🙏 muscle 💪 point_right 👉 \
        point_left 👈 point_up 👆 point_down 👇 v ✌️ crossed_fingers 🤞 handshake 🤝 eyes 👀 brain 🧠 \
        heart ❤️ broken_heart 💔 sparkling_heart 💖 yellow_heart 💛 green_heart 💚 blue_heart 💙 purple_heart 💜 \
        star ⭐ star2 🌟 sparkles ✨ zap ⚡ fire 🔥 boom 💥 tada 🎉 confetti_ball 🎊 gift 🎁 balloon 🎈 trophy 🏆 medal 🏅 \
        rocket 🚀 airplane ✈️ car 🚗 bike 🚲 ship 🚢 sunny ☀️ cloud ☁️ umbrella ☔ snowflake ❄️ rainbow 🌈 earth_americas 🌎 \
        coffee ☕ tea 🍵 beer 🍺 wine_glass 🍷 pizza 🍕 hamburger 🍔 cake 🍰 apple 🍎 banana 🍌 \
        dog 🐶 cat 🐱 mouse 🐭 rabbit 🐰 fox_face 🦊 bear 🐻 panda_face 🐼 penguin 🐧 bug 🐛 bee 🐝 turtle 🐢 snake 🐍 \
        computer 💻 keyboard ⌨️ phone 📱 iphone 📱 email 📧 envelope ✉️ memo 📝 pencil2 ✏️ book 📖 books 📚 bookmark 🔖 \
        link 🔗 lock 🔒 unlock 🔓 key 🔑 bell 🔔 mag 🔍 bulb 💡 wrench 🔧 hammer 🔨 gear ⚙️ package 📦 chart_with_upwards_trend 📈 \
        calendar 📅 date 📅 clock1 🕐 hourglass ⌛ alarm_clock ⏰ warning ⚠️ no_entry ⛔ x ❌ heavy_check_mark ✔️ \
        white_check_mark ✅ ballot_box_with_check ☑️ question ❓ exclamation ❗ information_source ℹ️ arrow_right ➡️ \
        arrow_left ⬅️ arrow_up ⬆️ arrow_down ⬇️ recycle ♻️ construction 🚧 rotating_light 🚨 checkered_flag 🏁 \
        pushpin 📌 paperclip 📎 scissors ✂️ art 🎨 musical_note 🎵 headphones 🎧 video_game 🎮 camera 📷 movie_camera 🎥 \
        hundred 💯 100 💯 moneybag 💰 dollar 💵 gem 💎 crown 👑 lipstick 💄 ring 💍 globe_with_meridians 🌐 \
        seedling 🌱 evergreen_tree 🌲 deciduous_tree 🌳 cactus 🌵 rose 🌹 sunflower 🌻 four_leaf_clover 🍀 \
        bangbang ‼️ heavy_plus_sign ➕ heavy_minus_sign ➖ copyright © registered ® tm ™ \
        lady_beetle 🐞 ant 🐜 whale 🐳 octopus 🐙 unicorn 🦄 dragon 🐉 hatching_chick 🐣 sparkle ❇️ new 🆕 ok 🆗 sos 🆘 \
        mega 📣 loudspeaker 📢 speech_balloon 💬 thought_balloon 💭 zzz 💤 wastebasket 🗑️ file_folder 📁 open_file_folder 📂 \
        clipboard 📋 pin 📍 triangular_flag_on_post 🚩 shipit 🚢 octocat 🐙 lipstick 💄 beers 🍻 champagne 🍾 cookie 🍪
        """
        let parts = list.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        var m: [String: String] = [:]
        for k in stride(from: 0, to: parts.count - 1, by: 2) { m[parts[k]] = parts[k + 1] }
        return m
    }()
}

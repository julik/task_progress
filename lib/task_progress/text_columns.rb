# frozen_string_literal: true
# rbs_inline: enabled

class TaskProgress
  # How many columns a text takes up on a terminal, which is not how many characters it has:
  # Chinese, Japanese and Korean ones and most emoji take two, combining marks none. Where
  # terminals disagree - over emoji joined into one, say - it goes by the larger number, so a
  # line cut to fit never wraps
  module TextColumns
    WIDE = /[\p{Han}\p{Hangul}\p{Hiragana}\p{Katakana}\p{Bopomofo}\p{Yi}\p{Tangut}\p{Nushu}\p{Emoji_Presentation}\u2329\u232A\u2630-\u2637\u268A-\u268F\u2E80-\u303E\u3041-\u33FF\u4DC0-\u4DFF\uFE10-\uFE19\uFE30-\uFE6F\uFF01-\uFF60\uFFE0-\uFFE6\u{18B00}-\u{18CFF}\u{1D300}-\u{1D376}\u{1F200}-\u{1F265}&&[^\uFF61-\uFFDC\u{1F1E6}-\u{1F1FF}]]/ #: Regexp
    # U+FE0F is left out: it asks for the emoji form of the character before it, which is a column wider
    ZERO = /[\p{Mn}\p{Me}\p{Cf}&&[^\uFE0F\u00AD\u0600-\u0605\u0890\u0891]]/ #: Regexp
    private_constant :WIDE, :ZERO

    # The columns `text` takes up
    #: (String) -> Integer
    def self.count(text)
      return text.length if text.ascii_only?
      text.length + text.scan(WIDE).length - text.scan(ZERO).length
    end

    # `text` if it fits in `room` columns, or as much of it as does with an ellipsis at the end
    #: (String, Integer) -> String
    def self.fit(text, room)
      return text if count(text) <= room
      return "" if room < 1
      left = room - 1
      "#{text.each_grapheme_cluster.take_while { (left -= count(it)) >= 0 }.join}…"
    end
  end
end

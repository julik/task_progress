require_relative "test_helper"

class TextColumnsTest < Minitest::Test
  def test_counts_columns_rather_than_characters
    {
      "" => 0, "plain" => 5, "é" => 1, "e\u0301" => 1, "░█✓…" => 4,
      "日本" => 4, "データ・センター" => 16, "한국" => 4, "「」、。" => 8, "ＡＢ" => 4, "ｱｲ" => 2,
      "🚀" => 2, "❤\uFE0F" => 2, "🇳🇱" => 2
    }.each { |text, columns| assert_equal columns, TaskProgress::TextColumns.count(text), text.inspect }
  end

  def test_fits_text_with_an_ellipsis
    {
      ["abc", 3] => "abc", ["abcd", 3] => "ab…", ["abcd", 1] => "…", ["abcd", 0] => "", ["abcd", -4] => "",
      ["日本語", 6] => "日本語", ["日本語", 5] => "日本…", ["日本語", 4] => "日…",
      ["e\u0301e\u0301e\u0301", 2] => "e\u0301…"
    }.each { |(text, room), fitted| assert_equal fitted, TaskProgress::TextColumns.fit(text, room), [text, room].inspect }
  end
end

# frozen_string_literal: true

require "test/unit"
require_relative "../public/glossary"

class GlossaryTest < Test::Unit::TestCase
  def keys(text)
    Glossary.segments(text).map { |part, key| key ? [part, key] : nil }.compact
  end

  def test_segments_rebuild_the_original_text
    text = "十旭日 生酛純米原酒「鏡草80」仕込31 火入原酒"
    assert_equal(text, Glossary.segments(text).map(&:first).join)
  end

  def test_plain_text_is_one_segment
    assert_equal([["地下セラー", nil]], Glossary.segments("地下セラー"))
    assert_equal([], Glossary.segments(""))
  end

  def test_terms_the_user_asked_for
    assert_equal([["純米", "純米酒"], ["ひやおろし", "ひやおろし"]], keys("誉池月 純米 山田錦 60 ひやおろし").reject { |_, k| k == "山田錦" })
    assert_equal([["純米吟醸", "純米吟醸酒"]], keys("七冠馬 純米吟醸 漆黒のS"))
    assert_equal([["生酛純米酒", "生酛純米酒"], ["加水", "加水"], ["火入", "火入れ"]], keys("十旭日 生酛純米酒「大呂御幡の元氣米」加水火入"))
  end

  def test_longest_term_wins
    assert_equal([["特別純米酒", "特別純米酒"]], keys("扶桑鶴 特別純米酒"))
    assert_equal([["生酛純米", "生酛純米酒"], ["原酒", "原酒"]], keys("生酛純米原酒"))
    assert_equal([["アミノ酸度", "アミノ酸度"]], keys("アミノ酸度"))
    assert_equal([["瓶火入れ", "瓶火入れ"]], keys("その後瓶火入れ。"))
    assert_equal([["ひや", "ひや"], ["常温", "ひや"], ["燗", "燗"]], keys("ひや（常温）・燗"))
  end

  def test_brew_year_takes_the_era_and_digits_before_by
    assert_equal([["2025BY", "BY"]], keys("2025BY"))
    assert_equal([["R1BY", "BY"], ["2019BY", "BY"]], keys("R1BY (2019BY)"))
    assert_equal([["H30BY", "BY"]], keys("H30BY仕込23号").first(1))
    assert_equal([["30BY", "BY"], ["熟成酒", "熟成酒"]], keys("30BY熟成酒。"))
  end

  def test_every_needle_resolves_to_an_entry
    Glossary::NEEDLES.each_value do |list|
      list.each do |needle, key|
        entry = Glossary.entry(key)
        assert_not_nil(entry, "#{needle} -> #{key}")
        assert_false(entry["body"].empty?)
        # 出典を確かめられなかった語は source が nil で、リンクを出さない。
        assert_match(%r{\Ahttps://}, Glossary::SOURCES.fetch(entry["source"])["url"]) if entry["source"]
      end
    end
    assert_nil(Glossary.entry("存在しない用語"))
  end

  def test_brew_year_period
    assert_equal("R7BY は令和7酒造年度（2025BY）。2025年7月1日〜2026年6月30日に造られた酒です。", Glossary.brew_year("R7BY", 2026))
    assert_equal("2024BY は令和6酒造年度（2024BY）。2024年7月1日〜2025年6月30日に造られた酒です。", Glossary.brew_year("2024BY", 2026))
    assert_equal("H30BY は平成30酒造年度（2018BY）。2018年7月1日〜2019年6月30日に造られた酒です。", Glossary.brew_year("H30BY", 2026))
    assert_equal("R1BY は令和元酒造年度（2019BY）。2019年7月1日〜2020年6月30日に造られた酒です。", Glossary.brew_year("R1BY", 2026))
  end

  def test_brew_year_without_an_era_is_the_latest_era_that_has_reached_that_year
    assert_equal("30BY は平成30酒造年度（2018BY）。2018年7月1日〜2019年6月30日に造られた酒です。", Glossary.brew_year("30BY", 2026))
    assert_match(/令和8酒造年度（2026BY）/, Glossary.brew_year("8BY", 2026))
    assert_match(/平成9酒造年度（1997BY）/, Glossary.brew_year("9BY", 2026))
    assert_match(/令和9酒造年度（2027BY）/, Glossary.brew_year("9BY", 2027))
    assert_match(/昭和63酒造年度（1988BY）/, Glossary.brew_year("63BY", 2026))
  end

  def test_brew_year_that_cannot_be_read
    assert_nil(Glossary.brew_year("BY", 2026))
    assert_nil(Glossary.brew_year("RxBY", 2026))
    assert_nil(Glossary.brew_year("0BY", 2026))
    assert_nil(Glossary.brew_year("99BY", 2026))
  end
end

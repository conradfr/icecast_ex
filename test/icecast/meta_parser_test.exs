defmodule Icecast.MetaParserTest do
  use ExUnit.Case, async: true

  alias Icecast.MetaParser

  test "reads the quoted values" do
    assert MetaParser.parse("StreamTitle='Daft Punk - One';StreamUrl='http://x/y.jpg?a=b';\0\0\0") ==
             %{"StreamTitle" => "Daft Punk - One", "StreamUrl" => "http://x/y.jpg?a=b"}
  end

  test "keeps the semicolons of a quoted value" do
    for title <- [
          "&#1057;&#1040; - &#1042;",
          "Tom &amp; Jerry - Z",
          "A; B - C",
          "A - B; C=D",
          "It's; Me - Don't"
        ] do
      assert MetaParser.parse("StreamTitle='#{title}';StreamUrl='a;b';") ==
               %{"StreamTitle" => title, "StreamUrl" => "a;b"}
    end
  end

  test "reads the empty and the unquoted values" do
    assert MetaParser.parse("StreamTitle='';StreamUrl=;bitrate=128;") ==
             %{"StreamTitle" => "", "StreamUrl" => "", "bitrate" => "128"}
  end

  test "does not need the last semicolon" do
    assert MetaParser.parse("StreamTitle='A - B'") == %{"StreamTitle" => "A - B"}
  end

  test "keeps what it can from malformed metadata" do
    assert MetaParser.parse("StreamTitle='A - B';junk;StreamUrl='x';") ==
             %{"StreamTitle" => "A - B", "StreamUrl" => "x"}

    # no closing quote
    assert MetaParser.parse("StreamTitle='A - B") == %{"StreamTitle" => "A - B"}
    assert MetaParser.parse("no pair") == %{}
    assert MetaParser.parse("") == %{}
  end

  test "accepts other encodings than utf-8" do
    assert MetaParser.parse("StreamTitle='Beyonc\xE9; X - Y';") ==
             %{"StreamTitle" => "Beyonc\xE9; X - Y"}
  end
end

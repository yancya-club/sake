# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "tmpdir"
require "sake_spinel/static_files"
require "sake_spinel/jwks_fetcher"

# The parts of the Fluxpinel server that are plain Ruby, on CRuby.
class SpinelSupportTest < Test::Unit::TestCase
  def test_static_files_do_not_follow_a_link_out_of_the_root
    Dir.mktmpdir do |dir|
      root = File.join(dir, "public")
      FileUtils.mkdir_p(File.join(root, "css"))
      File.write(File.join(root, "css", "site.css"), "body {}")
      File.write(File.join(dir, "secret.txt"), "secret")
      File.symlink(File.join(dir, "secret.txt"), File.join(root, "leak.txt"))
      File.symlink(File.join(root, "css", "site.css"), File.join(root, "alias.css"))

      files = SakeSpinel::StaticFiles.new(root)
      get = ->(path) { files.call({ "REQUEST_METHOD" => "GET", "PATH_INFO" => path }) }

      assert_equal(200, get.("/css/site.css")[0])
      assert_equal(200, get.("/alias.css")[0])
      assert_equal(404, get.("/leak.txt")[0])
    end
  end

  def test_jwks_fetcher_keeps_the_last_keys_when_a_fetch_fails
    answers = [
      ['{"keys":[{"kid":"a"}]}', true],
      ["", false],
      ["not json", true],
      ['{"keys":[{"kid":"b"}]}', true]
    ]
    urls = []
    fetcher = SakeSpinel::JwksFetcher.new(
      lambda { |url|
        urls << url
        answers.shift
      }
    )

    assert_equal({ "keys" => [{ "kid" => "a" }] }, fetcher.call("https://example.com/certs"))
    assert_equal({ "keys" => [{ "kid" => "a" }] }, fetcher.call("https://example.com/certs"))
    assert_equal({ "keys" => [{ "kid" => "a" }] }, fetcher.call("https://example.com/certs"))
    assert_equal({ "keys" => [{ "kid" => "b" }] }, fetcher.call("https://example.com/certs"))
    assert_equal(["https://example.com/certs"] * 4, urls)
  end

  def test_jwks_fetcher_has_no_keys_before_the_first_good_fetch
    fetcher = SakeSpinel::JwksFetcher.new(->(_url) { ["", false] })

    assert_equal({ "keys" => [] }, fetcher.call("https://example.com/certs"))
  end

  def test_jwks_fetcher_fetches_https_only
    assert_include(SakeSpinel::JwksFetcher::CURL, "=https")
  end
end

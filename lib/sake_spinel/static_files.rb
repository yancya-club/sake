# frozen_string_literal: true

module SakeSpinel
  # Serves the files of one directory to GET and HEAD. It stands in for
  # Rack::Files: `call(env)` answers `[status, headers, body]`.
  class StaticFiles
    CONTENT_TYPES = {
      ".html" => "text/html; charset=utf-8",
      ".css" => "text/css; charset=utf-8",
      ".wasm" => "application/wasm",
      ".rb" => "text/plain; charset=utf-8",
      ".js" => "text/javascript; charset=utf-8",
      ".json" => "application/json; charset=utf-8",
      ".svg" => "image/svg+xml",
      ".jpg" => "image/jpeg",
      ".jpeg" => "image/jpeg",
      ".png" => "image/png",
      ".webp" => "image/webp",
      ".ico" => "image/x-icon",
      ".txt" => "text/plain; charset=utf-8",
      ".webmanifest" => "application/manifest+json"
    }.freeze

    def initialize(root)
      @root = File.realpath(root)
    end

    def call(env)
      method = env["REQUEST_METHOD"]
      unless method == "GET" || method == "HEAD"
        return plain(405, "Method Not Allowed", { "allow" => "GET, HEAD" })
      end

      path = resolve(env["PATH_INFO"].to_s)
      return plain(404, "File not found") if path.nil?

      mtime = File.mtime(path).utc.strftime("%a, %d %b %Y %H:%M:%S GMT")
      headers = {
        "content-type" => CONTENT_TYPES[File.extname(path).downcase] || "application/octet-stream",
        "last-modified" => mtime
      }
      return [304, headers, []] if env["HTTP_IF_MODIFIED_SINCE"] == mtime

      [200, headers, [File.binread(path)]]
    end

    private

    # The file that `request_path` names, or nil when it is not a file under
    # the root. A `..` segment, a NUL and a percent escape are refused: no
    # file of the site needs one. A link is followed, and the file it leads
    # to has to be under the root too.
    def resolve(request_path)
      return nil if request_path.include?("\0") || request_path.include?("%") || request_path.include?("\\")

      segments = request_path.split("/")
      return nil if segments.include?("..")

      path = File.expand_path(File.join(@root, *segments))
      return nil unless path.start_with?("#{@root}/")
      return nil unless File.file?(path) && File.readable?(path)

      real = File.realpath(path)
      real.start_with?("#{@root}/") ? real : nil
    end

    def plain(status, message, extra = {})
      [status, { "content-type" => "text/plain; charset=utf-8" }.merge(extra), ["#{message}\n"]]
    end
  end
end

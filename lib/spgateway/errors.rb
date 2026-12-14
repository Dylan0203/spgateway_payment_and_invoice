# frozen_string_literal: true
module Spgateway
  # Generic Spgateway exception class.
  class SpgatewayError < StandardError; end
  class MissingOption < SpgatewayError; end
  class MissingParameter < SpgatewayError; end
  class InvalidMode < SpgatewayError; end
  class UnsupportedType < SpgatewayError; end

  # The API answered with something that is not an API response (e.g. an edge proxy's
  # "Access Denied" page), so whether the request was carried out is unknown.
  # The message stays the same for every such page so error trackers group them;
  # the page itself is in #body, as valid UTF-8.
  class UnexpectedResponse < SpgatewayError
    attr_reader :http_status, :body

    # http_status is the String Net::HTTP gives (e.g. '403').
    def initialize(http_status = nil, body = nil)
      @http_status = http_status
      @body = body
      super("response is not in API format (HTTP #{http_status})")
    end
  end
end

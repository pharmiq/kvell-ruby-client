# frozen_string_literal: true

require 'base64'
require 'digest'
require 'openssl'

module Kvell
  # Подпись выплаты (X-Signature запроса POST /v1/orders/payout/sbp), одна из двух схем Kvell:
  # - задан закрытый ключ мерчанта (payout_private_key): RSA/SHA-256, PKCS#1 v1.5,
  #   от точного JSON тела с secret_key в конце, в Base64
  #   (https://docs.kvell.group/payout/signature/). Открытую часть ключа загружает поддержка Kvell;
  # - иначе прежняя схема: SHA-256 от api_key, JSON тела и ключа выплат payout_secret_key, hex.
  class PayoutSignature
    OPTIONS = %i[api_key secret_key payout_secret_key payout_private_key].freeze

    # @param payout_private_key [OpenSSL::PKey::RSA, String, nil] закрытый RSA-ключ: объект, PEM
    #   или DER (PKCS#8 или PKCS#1) в Base64 одной строкой, как его хранит переменная окружения
    def initialize(api_key:, secret_key:, payout_secret_key:, payout_private_key:)
      @api_key = api_key
      @secret_key = secret_key
      @payout_secret_key = payout_secret_key
      @rsa_key = self.class.rsa_private_key(payout_private_key) unless payout_private_key.nil?
    end

    # @param body [String] JSON тела ровно в том виде, в каком он уходит в API
    # @return [String] значение X-Signature
    def call(body)
      return Digest::SHA256.hexdigest("#{api_key}#{body}#{payout_secret_key}") if rsa_key.nil?

      Base64.strict_encode64(rsa_key.sign(OpenSSL::Digest.new('SHA256'), "#{body}#{secret_key}"))
    end

    def rsa?
      !rsa_key.nil?
    end

    # Ключи в консоли и логах не показываются
    def inspect
      "#<#{self.class.name} #{rsa? ? 'rsa' : 'sha256'}>"
    end

    # @raise [ArgumentError] значение не закрытый RSA-ключ; само значение в сообщение не попадает
    def self.rsa_private_key(value)
      key = read_key(value)
      return key if key.is_a?(OpenSSL::PKey::RSA) && key.private?

      raise ArgumentError, 'Kvell payout_private_key is not an RSA private key'
    end

    def self.read_key(value)
      return value if value.is_a?(OpenSSL::PKey::PKey)

      text = value.to_s.strip
      OpenSSL::PKey.read(text.include?('-----BEGIN') ? text : Base64.strict_decode64(text))
    rescue OpenSSL::PKey::PKeyError, ArgumentError
      nil
    end
    private_class_method :read_key

    private

    attr_reader :api_key, :secret_key, :payout_secret_key, :rsa_key
  end
end

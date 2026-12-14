# Kvell

Client for [Kvell API](https://docs.kvell.group/): SBP payouts (bank list, payout possibility check and its
status, payout, payout status, «Поручение СБП» PDF).

## Payout signature

Every request except the bank list is signed with SHA-256 of `api_key`, the request parameters and
`secret_key`. The payout request (`POST /v1/orders/payout/sbp`) is signed by one of two Kvell schemes
(`Kvell::PayoutSignature`):

- `payout_private_key` is set: RSA/SHA-256 (PKCS#1 v1.5) with the merchant's private key over the exact JSON
  body followed by `secret_key`, Base64 ([docs](https://docs.kvell.group/payout/signature/)). The merchant
  generates the key pair (`openssl genrsa 4096`) and Kvell support loads the public key for the shop. The key
  is accepted as an `OpenSSL::PKey::RSA`, PEM, or DER (PKCS#8 or PKCS#1) in Base64 on one line.
- otherwise the earlier scheme: SHA-256 of `api_key`, the JSON body and a separate `payout_secret_key`.

The body is serialized once, so the signed string is exactly the one sent.

```ruby
client = Kvell::Client.new(api_endpoint: 'https://api.pay.kvell.group', api_key: '…', secret_key: '…',
                           payout_private_key: ENV.fetch('KVELL_PAYOUT_PRIVATE_KEY'))
client.pay(Kvell::Requests::Pay.new(amount: 15_000, phone: '79991234567', bank_id: '100000000008',
                                    fio: 'Иванов Иван Иванович', fio_check: true,
                                    transaction: 'payout-1', description: 'Выплата по договору 42'))
```

Options a client is not given fall back to the global `Kvell.configure` settings.

## Development

```bash
bundle exec rspec spec/kvell
bundle exec rubocop
```

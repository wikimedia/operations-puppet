# SPDX-License-Identifier: Apache-2.0
# @summary provisions scripts needed to sign ssh server certificates
# @param ensure ensurable param
# @param ca_key_id human-readable name for the CA key
# @param ca_key_secret path to pass to secret() to get the ca key
# @param ca_key_path the path for ca_key, mutually exclusive with ca_key_secret
class profile::ssh::ca (
  Wmflib::Ensure       $ensure        = lookup('profile::ssh::ca::ensure',        {default_value => 'absent'}),
  Optional[String[1]]  $ca_key_id     = lookup('profile::ssh::ca::ca_key_id',     {default_value => undef}),
  Optional[String[1]]  $ca_key_secret = lookup('profile::ssh::ca::ca_key_secret', {default_value => undef}),
  Optional[Stdlib::Absolutepath] $ca_key_path = lookup('profile::ssh::ca::ca_key_path', {default_value => undef}),
) {
  if $ensure == 'present' {
    if $ca_key_id == undef {
      fail('profile::ssh::ca: ca_key_id must be specified when ensure is present')
    }
    if ($ca_key_secret == undef) == ($ca_key_path == undef) {
      fail('profile::ssh::ca: exactly one of ca_key_secret or ca_key_path must be provided when ensure is present')
    }
  }

  file { '/etc/ssh/ca-key-id.txt':
    ensure  => stdlib::ensure($ensure, 'file'),
    owner   => 'root',
    group   => 'root',
    mode    => '0444',
    content => $ca_key_id,
  }

  $ca_content = $ensure ? {
    'present' => $ca_key_secret ? {
      undef   => file($ca_key_path),
      default => secret($ca_key_secret),
    },
    default   => undef,
  }

  file { '/etc/ssh/ca':
    ensure    => stdlib::ensure($ensure, 'file'),
    owner     => 'puppet',
    group     => 'puppet',
    mode      => '0400',
    content   => $ca_content,
    show_diff => false,
  }
}

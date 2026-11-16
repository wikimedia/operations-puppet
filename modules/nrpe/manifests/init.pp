# Class: nrpe
#
# This installes nrpe packages, ensures service is running and collects all
# configuration
class nrpe (
    Array[Stdlib::Host] $allowed_hosts = ['127.0.0.1'],
) {
    package { [
        'monitoring-plugins',
        'monitoring-plugins-basic',
        'monitoring-plugins-standard',
        # Dep for check_curl plugin
        # part of the recommended set for monitoring-plugins-standard
        # not installed by default (T388680)
        'liburiparser1',
    ]:
        ensure => present,
    }

    # Use a way too complex set of virtual resources with a custom fact
    # to work around Puppet's inflexible catalog compilation order. There
    # are four relevant scenarios here:
    #  1) Host with no NRPE installed and no checks provisioned
    #     - Nothing realises the nrpe::daemon resource and NRPE
    #       is not installed.
    #  2) Host with no NRPE but checks provisioned
    #     - nrpe::check realises the nrpe::daemon resource with the
    #       default ensure => present, so NRPE gets installed and the
    #       check provisioned as usual.
    #  3) Host with NRPE installed and checks provisioned
    #     - nrpe::check and this file both realise the nrpe::daemon
    #       resource and NRPE continues to be installed as usual.
    #  4) Host with NRPE installed but no checks provisioned.
    #     - On the first Puppet run, since the check is present, this
    #       file realises the nrpe::daemon resource, which triggers
    #       the purging mechanism of the nrpe.d directory.
    #     - On the next Puppet run, since the nrpe_checks fact is present
    #       but empty, this class realises nrpe::daemon with ensure => absent,
    #       uninstalling NRPE.
    #     - On all following Puppet runs, nothing realises the nrpe::daemon
    #       resource and NRPE is not installed.
    #     - There is a chance that a timing issue where the only NRPE check
    #       is removed and added back on the next run will result in NRPE
    #       being accidentally removed and then being added back on the next
    #       run (which is like scenario (2) at that point).
    # Given that the requirements here are:
    #  1) nrpe::check should do nothing without this class present
    #  2) This class present with at least a single nrpe::check resource
    #     should ensure NRPE is installed
    #  3) This class present without any nrpe::check resources should
    #     uninstall NRPE
    # I could not find any other combination of virtual resources and resource
    # ordering to do the same thing regardless of the order of this class and
    # the check resources.
    @nrpe::daemon { 'nrpe': }
    if 'nrpe_checks' in $facts {
        if $facts['nrpe_checks'] == [] {
            Nrpe::Daemon <| |> {
                ensure => absent,
            }
        } else {
            Nrpe::Daemon <| |>
        }
    }
}

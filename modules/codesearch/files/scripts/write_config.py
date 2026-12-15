#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""
Generate a hound config.json file
Copyright (C) 2017-2018 Kunal Mehta <legoktm@debian.org>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
"""

import argparse
import base64
from configparser import ConfigParser
import functools
import json
import os
import requests
import subprocess
from typing import List
from urllib.parse import urlparse
import yaml

# 90 minutes
POLL = 90 * 60 * 1000
DATA = '/srv/hound'
# Code hosts run by Wikimedia, the only ones used with --wmf-only
WMF_HOSTS = {
    'gerrit.wikimedia.org',
    'gerrit-replica.wikimedia.org',
    'gitlab.wikimedia.org',
    'netbox-exports.wikimedia.org',
}


@functools.lru_cache()
def get_extdist_repos() -> dict:
    r = requests.get(
        'https://www.mediawiki.org/w/api.php',
        params={
            "action": "query",
            "format": "json",
            'formatversion': "2",
            "list": "extdistrepos"
        }
    )
    r.raise_for_status()

    return r.json()


@functools.lru_cache()
def parse_gitmodules(url):
    r = requests.get(url)
    r.raise_for_status()
    config = ConfigParser()
    config.read_string(r.text)
    repos = []
    for section in config.sections():
        # TODO: Use a proper URL parser instead of string manipulation
        url = config[section]['url']
        if url.endswith('.git'):
            url = url[:-4]
        if 'github.com' in url:
            name = url.replace('git@github.com:', '').replace('https://github.com/', '')
            repos.append((name, gh_repo(name)))
        elif 'bitbucket.org' in url:
            name = url.replace('https://bitbucket.org/', '')
            repos.append((name, bitbucket_repo(name)))
        elif 'gitlab.com' in url:
            name = url.replace('https://gitlab.com/', '')
            repos.append((name, gitlab_repo(name)))
        elif 'gitlab.wikimedia.org' in url:
            name = url.replace('https://gitlab.wikimedia.org/', '')
            repos.append((name, wmf_gitlab_repo(name)))
        elif 'invent.kde.org' in url:
            name = url.replace('https://invent.kde.org/', '')
            repos.append((name, generic_repo(name, host='invent.kde.org')))
        else:
            # We sometimes discover entirely new code hosts via
            # https://github.com/MWStake/nonwmf-extensions/blob/master/.gitmodules
            #
            # Avoid hard-failing nightly indexing cronjob on this (T383192)
            #
            # TODO: gitlab.wikibase.nl hosts WSSemanticParsedText as of Dec 2024.
            # Should we implement a general gitlab handler?
            # Security-wise, is it safe to do so?
            #
            # TODO: codeberg.org hosts CheckRegistrationEmailDomains as of Dec 2024.
            print(f'Skip unsupported remote URL: {url}')

    return repos


def _get_gerrit_file(gerrit_name: str, path: str) -> str:
    url = f'https://gerrit.wikimedia.org/g/{gerrit_name}/+/master/{path}?format=TEXT'
    print('Fetching ' + url)
    r = requests.get(url)
    return base64.b64decode(r.text).decode()


def _get_gitlab_file(repo_name: str, path: str, branch="master") -> str:
    url = f'https://gitlab.wikimedia.org/{repo_name}/-/raw/{branch}/{path}'
    print('Fetching ' + url)
    r = requests.get(url)
    return r.text


@functools.lru_cache()
def _settings_yaml() -> dict:
    return yaml.safe_load(_get_gitlab_file('repos/releng/release',
                                           'make-release/settings.yaml', branch='main'))


def gerrit_prefix_list(prefix: str) -> dict:
    """Generator based on Gerrit prefix search"""
    req = requests.get('https://gerrit.wikimedia.org/r/projects/', params={
        'p': prefix,
    })
    req.raise_for_status()
    data = json.loads(req.text[4:])
    repos = {}
    for repo in data:
        info = data[repo]
        if info['state'] != 'ACTIVE':
            continue
        repos[repo] = repo_info(repo)

    return repos


def bundled_repos() -> List[str]:
    return [name for name in _settings_yaml()['bundles']['base']]


def wikimedia_deployed_repos() -> List[str]:
    return [name for name in _settings_yaml()['bundles']['wmf_core']]


def repo_info(gerrit_name: str) -> dict:
    return {
        'url': f'https://gerrit-replica.wikimedia.org/r/{gerrit_name}.git',
        'url-pattern': {
            'base-url': 'https://gerrit.wikimedia.org/g/' +
                        '%s/+/{rev}/{path}{anchor}' % gerrit_name,
            'anchor': '#{line}'
        },
        'ms-between-poll': POLL,
    }


def bitbucket_repo(bb_name: str) -> dict:
    return {
        'url': f'https://bitbucket.org/{bb_name}.git',
        'url-pattern': {
            'base-url': 'https://bitbucket.org/%s/src/{rev}/{path}' % bb_name,
            # The anchor syntax used by bitbucket is too complicated for hound to
            # be able to generate. It's `#basename({path})-{line}`.
            'anchor': ''
        },
        'ms-between-poll': POLL,
    }


def gogs_repo(repo_name: str, host: str) -> dict:
    return {
        'url': f'https://{host}/{repo_name}',
        # The default in Hound uses /blob/, which does something else in Gogs.
        # The file browser in Gogs uses /src/ instead.
        # https://phabricator.wikimedia.org/T304879
        'url-pattern': {
            'base-url': '{url}/src/{rev}/{path}{anchor}',
            'anchor': '#L{line}'
        },
        'ms-between-poll': POLL,
    }


def generic_repo(repo_name: str, host: str) -> dict:
    return {
        'url': f'https://{host}/{repo_name}',
        'ms-between-poll': POLL,
    }


def gitlab_repo(gl_name: str) -> dict:
    return generic_repo(gl_name, 'gitlab.com')


def gh_repo(gh_name: str) -> dict:
    return generic_repo(gh_name, 'github.com')


def wmf_gitlab_repo(name: str) -> dict:
    return {
        'url': f'https://gitlab.wikimedia.org/{name}.git',
        'url-pattern': {
            'base-url': 'https://gitlab.wikimedia.org/%s/-/tree/{rev}/{path}{anchor}' % name,
            'anchor': '#L{line}'
        },
        'ms-between-poll': POLL,
    }


def wmf_gitlab_group_projects(group: str) -> dict:
    """Recursively list all repos within a specific group"""
    group = group.strip('/')
    repos = {}
    max_pages = 100
    next_page = 1
    # Ignore problematic repos (T413322)
    ignore = {'abstract-wiki-prototype'}
    while next_page and next_page <= max_pages:
        resp = requests.get(
            f"https://gitlab.wikimedia.org/groups/{group}/-/children.json",
            params={'per_page': 100, "page": next_page}
        )
        resp.raise_for_status()
        if resp.headers.get('X-Next-Page'):
            next_page = int(resp.headers['X-Next-Page'])
        else:
            next_page = False
        for child in resp.json():
            if child.get("archived", False):
                continue
            if child["name"] in ignore:
                continue
            child_path = child["relative_path"].lstrip("/")
            if child["type"] == "group":
                repos.update(wmf_gitlab_group_projects(group=child_path))
            elif child["type"] == "project":
                repos[child_path] = wmf_gitlab_repo(name=child_path)

    return repos


def make_conf(name, args, core=False, exts=False, skins=False, ooui=False,
              operations=False, armchairgm=False, twn=False, milkshake=False,
              bundled=False, vendor=False, wikimedia=False, pywikibot=False,
              services=False, libs=False, analytics=False, puppet=False,
              shouthow=False, schemas=False, wmcs=False, devtools=False,
              apps=False, wdp=False):
    conf = {
        'max-concurrent-indexers': 2,
        'dbpath': 'data',
        'vcs-config': {
            'git': {
                'detect-ref': True
            },
        },
        'repos': {}
    }

    if core:
        conf['repos']['MediaWiki core'] = repo_info('mediawiki/core')

    if pywikibot:
        conf['repos']['Pywikibot'] = repo_info('pywikibot/core')

    data = get_extdist_repos()
    if exts:
        # Sanity check (T223771)
        if not data['query']['extdistrepos']['extensions']:
            raise RuntimeError('Why are there no Gerrit extensions?')
        for ext in data['query']['extdistrepos']['extensions']:
            conf['repos']['Extension:%s' % ext] = repo_info(
                'mediawiki/extensions/%s' % ext
            )
        if not args.wmf_only:
            for repo_name, info in parse_gitmodules(
                    "https://raw.githubusercontent.com/MWStake/nonwmf-extensions/master/.gitmodules"
            ):
                conf['repos'][repo_name] = info

    if exts or wikimedia:
        # Include submodules of WMF-deployed extension repos (T365958)
        conf['repos']['VisualEditor core'] = repo_info('VisualEditor/VisualEditor')
        # Include Wikibase submodules (T339803)
        # Use plain repo name (unless lacking "wikibase" or off-Gerrit, then the npm/Packagist name).
        conf['repos']['wikibase-data-values-value-view'] = repo_info('data-values/value-view')
        conf['repos']['wikibase-serialization'] = gh_repo('wmde/WikibaseSerializationJavaScript')
        conf['repos']['wikibase-data-values'] = gh_repo('wmde/DataValuesJavaScript')
        conf['repos']['wikibase-data-model'] = gh_repo('wmde/WikibaseDataModelJavaScript')
        conf['repos']['wikibase/termbox'] = repo_info('wikibase/termbox')
        conf['repos']['wikibase/javascript-api'] = repo_info('wikibase/javascript-api')

    if skins:
        for skin in data['query']['extdistrepos']['skins']:
            conf['repos']['Skin:%s' % skin] = repo_info(
                'mediawiki/skins/%s' % skin
            )

        if not args.wmf_only:
            for repo_name, info in parse_gitmodules(
                    "https://raw.githubusercontent.com/MWStake/nonwmf-skins/master/.gitmodules"
            ):
                conf['repos'][repo_name] = info

    if puppet:
        conf['repos']['operations/puppet'] = repo_info('operations/puppet')
        conf['repos']['labs/private'] = repo_info('labs/private')

    if puppet or wmcs:
        conf['repos']['cloud/instance-puppet'] = repo_info('cloud/instance-puppet')
        # instance-puppet for the codfw1dev testing deployment
        conf['repos']['cloud/instance-puppet-dev'] = repo_info('cloud/instance-puppet-dev')

    if operations:
        conf['repos']['operations/dns'] = repo_info('operations/dns')
        # Special Netbox repo
        conf['repos']['netbox DNS'] = {
            'url': 'https://netbox-exports.wikimedia.org/dns',
            'url-pattern': {
                'base-url': 'https://netbox.wikimedia.org/',
                'anchor': '${line}'
            },
            'ms-between-poll': POLL,
        }

        conf['repos']['operations/mediawiki-config'] = repo_info('operations/mediawiki-config')

        conf['repos']['operations/alerts'] = repo_info('operations/alerts')
        conf['repos']['operations/cookbooks'] = repo_info('operations/cookbooks')
        conf['repos']['operations/deployment-charts'] = repo_info('operations/deployment-charts')
        conf['repos']['operations/docker-images/docker-pkg'] = repo_info('operations/docker-images/docker-pkg')
        conf['repos']['operations/docker-images/docker-report'] = repo_info('operations/docker-images/docker-report')
        conf['repos']['operations/docker-images/image-catalog'] = repo_info('operations/docker-images/image-catalog')
        conf['repos']['operations/docker-images/production-images'] = repo_info('operations/docker-images/production-images')
        conf['repos']['operations/homer/mock-private'] = repo_info('operations/homer/mock-private')
        conf['repos']['operations/homer/public'] = repo_info('operations/homer/public')
        conf['repos']['operations/software'] = repo_info('operations/software')
        conf['repos']['operations/software/benchmw'] = repo_info('operations/software/benchmw')
        conf['repos']['operations/software/censorship-monitoring'] = repo_info('operations/software/censorship-monitoring')
        conf['repos']['operations/software/cfssl-issuer'] = repo_info('operations/software/cfssl-issuer')
        conf['repos']['operations/software/conftool'] = repo_info('operations/software/conftool')
        conf['repos']['operations/software/cumin'] = repo_info('operations/software/cumin')
        conf['repos']['operations/software/dbtree'] = repo_info('operations/software/dbtree')
        conf['repos']['operations/software/debmonitor'] = repo_info('operations/software/debmonitor')
        conf['repos']['operations/software/ecs'] = repo_info('operations/software/ecs')
        conf['repos']['operations/software/external-monitoring'] = repo_info('operations/software/external-monitoring')
        conf['repos']['operations/software/homer'] = repo_info('operations/software/homer')
        conf['repos']['operations/software/homer/deploy'] = repo_info('operations/software/homer/deploy')
        conf['repos']['operations/software/httpbb'] = repo_info('operations/software/httpbb')
        conf['repos']['operations/software/keyholder'] = repo_info('operations/software/keyholder')
        conf['repos']['operations/software/klaxon'] = repo_info('operations/software/klaxon')
        conf['repos']['operations/software/mediabackups'] = repo_info('operations/software/mediabackups')
        conf['repos']['operations/software/netbox-extras'] = repo_info('operations/software/netbox-extras')
        conf['repos']['operations/software/puppet-compiler'] = repo_info('operations/software/puppet-compiler')
        conf['repos']['operations/software/puppetdb-microproxy'] = repo_info('operations/software/puppetdb-microproxy')
        conf['repos']['operations/software/python-poolcounter'] = repo_info('operations/software/python-poolcounter')
        conf['repos']['operations/software/pywmflib'] = repo_info('operations/software/pywmflib')
        conf['repos']['operations/software/service-checker'] = repo_info('operations/software/service-checker')
        conf['repos']['operations/software/spicerack'] = repo_info('operations/software/spicerack')
        conf['repos']['operations/software/statograph'] = repo_info('operations/software/statograph')
        conf['repos']['operations/software/swift-ring'] = repo_info('operations/software/swift-ring')
        conf['repos']['operations/software/swift-utils'] = repo_info('operations/software/swift-utils')
        conf['repos']['operations/software/tendril'] = repo_info('operations/software/tendril')
        conf['repos']['operations/software/thumbor-plugins'] = repo_info('operations/software/thumbor-plugins')
        conf['repos']['operations/software/transferpy'] = repo_info('operations/software/transferpy')
        conf['repos']['operations/software/wmfbackups'] = repo_info('operations/software/wmfbackups')
        conf['repos']['operations/software/wmfdb'] = repo_info('operations/software/wmfdb')
        conf['repos']['operations/software/wmfmariadbpy'] = repo_info('operations/software/wmfmariadbpy')

        conf['repos']['sre/acme-chief'] = wmf_gitlab_repo('repos/sre/acme-chief')
        conf['repos']['sre/conftool'] = wmf_gitlab_repo('repos/sre/conftool')
        conf['repos']['sre/fifo-log-demux'] = wmf_gitlab_repo('repos/sre/fifo-log-demux')
        conf['repos']['sre/knead-wikidough'] = wmf_gitlab_repo('repos/sre/knead-wikidough')
        conf['repos']['sre/liberica'] = wmf_gitlab_repo('repos/sre/liberica')
        conf['repos']['sre/libvmod-netmapper'] = wmf_gitlab_repo('repos/sre/libvmod-netmapper')
        conf['repos']['sre/libvmod-querysort'] = wmf_gitlab_repo('repos/sre/libvmod-querysort')
        conf['repos']['sre/libvmod-wmfuniq'] = wmf_gitlab_repo('repos/sre/libvmod-wmfuniq')
        conf['repos']['sre/prometheus-rdkafka-exporter'] = wmf_gitlab_repo('repos/sre/prometheus-rdkafka-exporter')
        conf['repos']['sre/purged'] = wmf_gitlab_repo('repos/sre/purged')
        conf['repos']['sre/pybal'] = wmf_gitlab_repo('repos/sre/pybal')
        conf['repos']['sre/sloth'] = wmf_gitlab_repo('repos/sre/sloth')
        conf['repos']['sre/slothslos'] = wmf_gitlab_repo('repos/sre/slothslos')
        conf['repos']['sre/varnishkafka'] = wmf_gitlab_repo('repos/sre/varnishkafka')

        conf['repos']['operations/dumps'] = repo_info('operations/dumps')

        conf['repos'].update(gerrit_prefix_list('performance/'))
        conf['repos'].update(gerrit_prefix_list('mediawiki/php/'))

    if devtools:
        # Continous integration T217716, T332995
        conf['repos'].update(gerrit_prefix_list('integration/'))
        conf['repos'].update(gerrit_prefix_list('mediawiki/tools/'))

        conf['repos']['fresh'] = repo_info('fresh')
        conf['repos']['mediawiki/vagrant'] = repo_info('mediawiki/vagrant')
        conf['repos']['jsdoc/wmf-theme'] = repo_info('jsdoc/wmf-theme')
        conf['repos']['testing-access-wrapper'] = repo_info('testing-access-wrapper')

        conf['repos']['scap'] = wmf_gitlab_repo('repos/releng/scap')
        conf['repos']['releng/release'] = wmf_gitlab_repo('repos/releng/release')
        conf['repos']['releng/jenkins-deploy'] = wmf_gitlab_repo('repos/releng/jenkins-deploy')
        conf['repos']['Blubber'] = wmf_gitlab_repo('repos/releng/blubber')
        conf['repos']['dev-images'] = wmf_gitlab_repo('repos/releng/dev-images')
        conf['repos']['patchdemo'] = wmf_gitlab_repo('repos/qte/catalyst/patchdemo')
        conf['repos']['catalyst-ci-charts'] = wmf_gitlab_repo('repos/test-platform/catalyst/ci-charts')

        conf['repos']['mw-node-qunit'] = gh_repo('wikimedia/mw-node-qunit')

        # (T354852) Important BlueSpice repos outside the extensions/ tree
        conf['repos']['BlueSpiceMWConfig'] = repo_info('bluespice/mw-config')
        conf['repos']['BlueSpiceMWConfigOverrides'] = repo_info('bluespice/mw-config/overrides')

        # T404517
        conf['repos'].update(wmf_gitlab_group_projects('repos/m3api'))

    if armchairgm:
        conf['repos']['ArmchairGM'] = gh_repo('mary-kate/ArmchairGM')

    if twn:
        conf['repos']['translatewiki.net'] = repo_info('translatewiki')

    if bundled:
        for repo_name in bundled_repos():
            conf['repos'][repo_name] = repo_info(repo_name)

    if wikimedia:
        for repo_name in wikimedia_deployed_repos():
            conf['repos'][repo_name] = repo_info(repo_name)
        # Include wmf-config (T214341)
        conf['repos']['operations/mediawiki-config'] = repo_info(
            'operations/mediawiki-config'
        )
        conf['repos']['WikimediaDebug'] = repo_info('performance/WikimediaDebug')
        conf['repos'].update(gerrit_prefix_list('mediawiki/php/'))

        conf['repos']['function-schemata'] = wmf_gitlab_repo(
            'repos/abstract-wiki/wikifunctions/function-schemata'
        )
        conf['repos']['wikilambda-cli'] = wmf_gitlab_repo(
            'repos/abstract-wiki/wikifunctions/wikilambda-cli'
        )

    if vendor:
        conf['repos']['mediawiki/vendor'] = repo_info('mediawiki/vendor')

    if services:
        conf['repos'].update(gerrit_prefix_list('mediawiki/services/'))
        conf['repos'].update(gerrit_prefix_list('wikimedia/discovery/'))
        conf['repos']['mwaddlink'] = repo_info('research/mwaddlink')
        conf['repos']['recommendation-api'] = repo_info('research/recommendation-api')
        conf['repos']['Wikidata Query GUI'] = wmf_gitlab_repo('repos/wmde/wikidata-query-gui')
        conf['repos']['New Lexeme form'] = gh_repo('wmde/new-lexeme-special-page')
        conf['repos']['Wikidata Query RDF'] = repo_info('wikidata/query/rdf')
        conf['repos']['iPoid'] = wmf_gitlab_repo('repos/mediawiki/services/ipoid')
        conf['repos']['Function Orchestrator'] = wmf_gitlab_repo(
            'repos/abstract-wiki/wikifunctions/function-orchestrator'
        )
        conf['repos']['Function Evaluator'] = wmf_gitlab_repo(
            'repos/abstract-wiki/wikifunctions/function-evaluator'
        )
        conf['repos']['portals'] = repo_info('wikimedia/portals')

    if libs:
        conf['repos'].update(gerrit_prefix_list('mediawiki/libs/'))
        conf['repos']['AhoCorasick'] = repo_info('AhoCorasick')
        conf['repos']['at-ease'] = repo_info('at-ease')
        conf['repos']['base-convert'] = repo_info('base-convert')
        conf['repos']['cdb'] = repo_info('cdb')
        conf['repos']['CLDRPluralRuleParser'] = repo_info('CLDRPluralRuleParser')
        conf['repos']['css-sanitizer'] = repo_info('css-sanitizer')
        conf['repos']['DeadlinkChecker'] = gh_repo('wikimedia/DeadlinkChecker')
        conf['repos']['HtmlFormatter'] = repo_info('HtmlFormatter')
        conf['repos']['jquery-client'] = repo_info('jquery-client')
        conf['repos']['mwbot-rs'] = wmf_gitlab_repo('repos/mwbot-rs/mwbot')
        conf['repos']['oauthclient-php'] = repo_info('mediawiki/oauthclient-php')
        conf['repos']['php-session-serializer'] = repo_info('php-session-serializer')
        conf['repos']['RelPath'] = repo_info('RelPath')
        conf['repos']['RunningStat'] = repo_info('RunningStat')
        conf['repos']['unicodejs'] = repo_info('unicodejs')
        conf['repos']['utfnormal'] = repo_info('utfnormal')
        conf['repos']['WrappedString'] = repo_info('WrappedString')
        conf['repos']['Purtle'] = repo_info('purtle')
        conf['repos']['TextCat'] = repo_info('wikimedia/textcat')
        conf['repos']['wvui'] = repo_info('wvui')
        conf['repos'].update(gerrit_prefix_list('design/'))
        conf['repos']['wikipeg'] = repo_info('wikipeg')

        # Wikibase libraries used via mediawiki/vendor or embedded in Wikibase repo
        #
        # (libs used via submodules are indexed under "exts" and "wikimedia" instead)
        conf['repos']['WikibaseDataModel'] = gh_repo('wmde/WikibaseDataModel')
        conf['repos']['WikibaseDataModelSerialization'] = gh_repo('wmde/WikibaseDataModelSerialization')
        conf['repos']['WikibaseDataModelServices'] = gh_repo('wmde/WikibaseDataModelServices')
        conf['repos']['WikibaseInternalSerialization'] = gh_repo('wmde/WikibaseInternalSerialization')
        conf['repos']['wikibase-vuejs-components'] = repo_info('wikibase/vuejs-components')

    if ooui:
        conf['repos']['oojs/core'] = repo_info('oojs/core')
        conf['repos']['oojs/ui'] = repo_info('oojs/ui')

    if milkshake:
        ms_repos = ['jquery.uls', 'jquery.ime', 'jquery.webfonts', 'jquery.i18n',
                    'language-data']
        for ms_repo in ms_repos:
            conf['repos'][ms_repo] = gh_repo('wikimedia/' + ms_repo)

    if analytics:
        conf["repos"].update(gerrit_prefix_list("analytics/"))
        conf["repos"].update(wmf_gitlab_group_projects("repos/data-engineering/"))
    if schemas:
        # schemas/event/ requested in T275705
        conf['repos'].update(gerrit_prefix_list('schemas/event/'))

    if shouthow:
        conf['repos']['ShoutHow'] = gogs_repo('ashley/ShoutHow', host='git.legoktm.com')

    if wmcs:
        #
        # WMCS infra and admin
        #
        conf['repos'].update(gerrit_prefix_list('operations/software/tools-'))
        conf['repos'].update(gerrit_prefix_list('cloud/toolforge/'))
        conf['repos'].update(gerrit_prefix_list('cloud/metricsinfra/'))
        conf['repos']['cloud/wmcs-cookbooks'] = repo_info('cloud/wmcs-cookbooks')
        conf['repos']['operations/docker-images/toollabs-images'] = repo_info(
            'operations/docker-images/toollabs-images'
        )
        conf['repos']['PAWS'] = gh_repo('toolforge/paws')
        conf['repos']['toolforge/quarry'] = gh_repo('toolforge/quarry')
        # custom horizon panels, but not upstream code
        conf['repos'].update(gerrit_prefix_list('openstack/horizon/wmf-'))
        # admin repos for cloud including toolforge
        conf['repos'].update(wmf_gitlab_group_projects('repos/cloud'))
        # T412604
        conf['repos']['Striker'] = repo_info('labs/striker')

        #
        # user repos for Toolforge, gadgets, and Cloud VPS projects
        #
        conf['repos'].update(gerrit_prefix_list('labs/tools/'))
        conf['repos'].update(gerrit_prefix_list('mediawiki/gadgets/'))
        conf['repos'].update(gerrit_prefix_list('wikipedia/gadgets/'))
        conf['repos'].update(gerrit_prefix_list('labs/codesearch'))
        conf['repos'].update(gerrit_prefix_list('labs/countervandalism/'))
        conf['repos']['toolforge/video2commons'] = gh_repo('toolforge/video2commons')
        # T371992
        conf['repos'].update(wmf_gitlab_group_projects('toolforge-repos'))
        conf['repos'].update(wmf_gitlab_group_projects('cloudvps-repos/deployment-prep'))

    if apps:
        conf['repos']['Wikipedia Android app'] = gh_repo('wikimedia/apps-android-wikipedia')
        conf['repos']['Wikipedia iOS app'] = gh_repo('wikimedia/wikipedia-ios')
        conf['repos']['Wikimedia Commons Android app'] = gh_repo('commons-app/apps-android-commons')

    if wdp:
        conf['repos'].update(wmf_gitlab_group_projects("repos/wikidata-platform/"))

    if args.wmf_only:
        conf['repos'] = filter_wmf_hosts(conf['repos'])

    dirname = f'hound-{name}'
    directory = os.path.join(DATA, dirname)
    if not os.path.isdir(directory):
        os.mkdir(directory)
    dest = os.path.join(directory, 'config.json')
    if os.path.exists(dest):
        with open(dest) as f:
            old = extract_urls(json.load(f))
    else:
        old = set()
    new = extract_urls(conf)
    # Write the new config always, in case names or other stuff changed
    print(f'{dirname}: writing new config')
    with open(dest, 'w') as f:
        json.dump(conf, f, indent='\t')
    if args.restart:
        if new != old:
            try:
                subprocess.check_call(['systemctl', 'status', dirname])
            except subprocess.CalledProcessError:
                print(f'{dirname}: not in systemd yet, skipping restart')
                return
            print(f'{dirname}: restarting...')
            subprocess.check_call(['systemctl', 'restart', dirname])
        else:
            print(f'{dirname}: config unchanged, skipping restart')


def entry_repos(entry: dict, args) -> dict:
    """repos for one entry of a group in repos.json"""
    if 'gerrit' in entry:
        return {entry.get('name', entry['gerrit']): repo_info(entry['gerrit'])}
    if 'gerrit_prefix' in entry:
        return gerrit_prefix_list(entry['gerrit_prefix'])
    if 'gitlab' in entry:
        return {entry.get('name', entry['gitlab']): wmf_gitlab_repo(entry['gitlab'])}
    if 'gitlab_group' in entry:
        return wmf_gitlab_group_projects(entry['gitlab_group'])
    if 'github' in entry:
        return {entry.get('name', entry['github']): gh_repo(entry['github'])}
    if 'gogs' in entry:
        return {entry.get('name', entry['gogs']): gogs_repo(entry['gogs'], host=entry['host'])}
    if 'extdist' in entry:
        # "extensions" or "skins"
        kind = entry['extdist']
        names = get_extdist_repos()['query']['extdistrepos'][kind]
        # Sanity check (T223771)
        if kind == 'extensions' and not names:
            raise RuntimeError('Why are there no Gerrit extensions?')
        label = {'extensions': 'Extension', 'skins': 'Skin'}[kind]
        return {f'{label}:{n}': repo_info(f'mediawiki/{kind}/{n}') for n in names}
    if 'gitmodules' in entry:
        if args.wmf_only:
            return {}
        return dict(parse_gitmodules(entry['gitmodules']))
    if 'release_bundle' in entry:
        return {n: repo_info(n) for n in _settings_yaml()['bundles'][entry['release_bundle']]}
    if 'hound' in entry:
        return {entry['name']: {**entry['hound'], 'ms-between-poll': POLL}}
    raise ValueError(f'Unknown entry in repos.json: {entry}')


def make_conf_from_json(name, groups, repos_json, args):
    """like make_conf(), with the groups and repos from repos.json"""
    unknown = set(groups) - set(repos_json['groups'])
    if unknown:
        raise ValueError(f'{name}: unknown groups {sorted(unknown)}')
    conf = {
        'max-concurrent-indexers': 2,
        'dbpath': 'data',
        'vcs-config': {
            'git': {
                'detect-ref': True
            },
        },
        'repos': {}
    }
    # in the order of the file, so later entries win on the same name
    for group, entries in repos_json['groups'].items():
        if group in groups:
            for entry in entries:
                conf['repos'].update(entry_repos(entry, args))

    if args.wmf_only:
        conf['repos'] = filter_wmf_hosts(conf['repos'])

    dirname = f'hound-{name}'
    directory = os.path.join(DATA, dirname)
    if not os.path.isdir(directory):
        os.mkdir(directory)
    dest = os.path.join(directory, 'config.json')
    if os.path.exists(dest):
        with open(dest) as f:
            old = extract_urls(json.load(f))
    else:
        old = set()
    new = extract_urls(conf)
    # Write the new config always, in case names or other stuff changed
    print(f'{dirname}: writing new config')
    with open(dest, 'w') as f:
        json.dump(conf, f, indent='\t')
    if args.restart:
        if new != old:
            try:
                subprocess.check_call(['systemctl', 'status', dirname])
            except subprocess.CalledProcessError:
                print(f'{dirname}: not in systemd yet, skipping restart')
                return
            print(f'{dirname}: restarting...')
            subprocess.check_call(['systemctl', 'restart', dirname])
        else:
            print(f'{dirname}: config unchanged, skipping restart')


def filter_wmf_hosts(repos: dict) -> dict:
    """only keep repos hosted by Wikimedia"""
    return {name: repo for name, repo in repos.items()
            if urlparse(repo['url']).hostname in WMF_HOSTS}


def extract_urls(conf) -> set:
    """extract a set of unique URLs from the config"""
    return {repo['url'] for repo in conf['repos'].values()}


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description='Generate hound configuration')
    parser.add_argument('--restart', help='Restart hound instances if necessary',
                        action='store_true')
    parser.add_argument('--wmf-only', help='Only index repos hosted by Wikimedia, '
                        'e.g. where there is no access to external code hosts',
                        action='store_true')
    parser.add_argument('--repos', help='Read the repos to index from this '
                        'repos.json (codesearch-config) instead of the lists here')
    return parser.parse_args(args=argv)


def main():
    args = parse_args()
    if args.repos:
        with open(args.repos) as f:
            repos_json = json.load(f)
        for name, groups in repos_json['profiles'].items():
            make_conf_from_json(name, groups, repos_json, args)
        return

    # "Search" profile should include everything unless there's a good reason
    make_conf('search', args,
              core=True,
              exts=True,
              skins=True,
              ooui=True,
              operations=True,
              puppet=True,
              twn=True,
              milkshake=True,
              pywikibot=True,
              services=True,
              libs=True,
              analytics=True,
              wmcs=True,
              schemas=True,
              devtools=True,
              apps=True,
              wdp=True,
              # A dead codebase used by just one person
              armchairgm=False,
              # All of these should already be included via core/exts/skins
              bundled=False,
              # T227704: Include vendor (upstream libraries, and duplicate of MW libs at pinned versions)
              vendor=True,
              # All of these should already be included via core/exts/skins
              wikimedia=False,
              # Heavily duplicates MediaWiki core + extensions
              shouthow=False,
              )

    make_conf('core', args, core=True)
    make_conf('pywikibot', args, pywikibot=True)
    make_conf('extensions', args, exts=True)
    make_conf('skins', args, skins=True)
    make_conf('things', args, exts=True, skins=True)
    make_conf('ooui', args, ooui=True)
    make_conf('operations', args, operations=True, puppet=True)
    make_conf('armchairgm', args, armchairgm=True)
    make_conf('milkshake', args, milkshake=True)
    make_conf('bundled', args, core=True, bundled=True, vendor=True)
    make_conf('deployed', args, core=True, wikimedia=True, vendor=True, services=True, schemas=True, wdp=True, apps=True)
    make_conf('services', args, services=True, wdp=True)
    make_conf('libraries', args, ooui=True, milkshake=True, libs=True)
    make_conf('analytics', args, analytics=True, schemas=True)
    make_conf('wmcs', args, wmcs=True)
    make_conf('puppet', args, puppet=True)
    make_conf('shouthow', args, shouthow=True)
    make_conf('devtools', args, devtools=True)
    make_conf('apps', args, apps=True)


if __name__ == '__main__':
    main()

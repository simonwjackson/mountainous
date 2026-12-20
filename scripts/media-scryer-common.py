"""Protected local API boundaries shared by the media migration commands."""
import argparse
from copy import deepcopy
import json
import os
from pathlib import Path
import stat
import tempfile
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

CREDENTIALS = Path('/var/lib/media-migration/credentials')
PASSWORD = CREDENTIALS / 'scryer-admin-password'
IDENTITY = CREDENTIALS / 'scryer.json'
SCOPES = {'MOVIE': '/srv/range/media/movies', 'SERIES': '/srv/range/media/tv',
          'ANIME': '/srv/range/media/tv/anime'}
ARR = {'sonarr': (8989, Path('/var/lib/sonarr/.config/NzbDrone/config.xml')),
       'radarr': (7878, Path('/var/lib/radarr/.config/Radarr/config.xml'))}


INDEXER_ROUTE = 'indexerId enabled categories priority'
CLIENT_ROUTE = 'clientId enabled category recentQueuePriority olderQueuePriority removeCompleted removeFailed seedingProfileId'
# updateLibrary REPLACES library settings: an omitted field deletes that
# library-scoped override (scryer-application/src/settings/runtime/library.rs:
# 1775-1807). searchLanguages is the one exception (kept when omitted, :1498).
# Every override is therefore read and written back unchanged.
SCALAR_OVERRIDES = ('requiredAudioLanguages', 'metadataLanguage', 'useSeasonFolders', 'qualityProfileId',
                    'requestQualityProfileIds', 'scoringPersona', 'fillerPolicy', 'recapPolicy',
                    'monitorSpecials', 'interSeasonMovies', 'monitorFillerMovies', 'nfoWriteOnImport',
                    'plexmatchWriteOnImport', 'importMode', 'setPermissionsLinux', 'fileChmod',
                    'folderChmod', 'chownGroup')
ROUTE_OVERRIDES = {'indexerRouting': INDEXER_ROUTE, 'downloadClientRouting': CLIENT_ROUTE}


def library_overrides(current):
    return {name: current[name + 'Override'] for name in SCALAR_OVERRIDES + tuple(ROUTE_OVERRIDES)
            if current[name + 'Override'] is not None}


# 0.21.15 has no per-key mutation or revision precondition. Serialize writers
# externally. graphql must return data, raise on errors and never retry a POST.
ROUTABLE = {'Simon Series': 'SERIES', 'Simon Movies': 'MOVIE', 'Anime': 'ANIME',
            'Family Series': 'SERIES', 'Family Movies': 'MOVIE'}
OVERRIDE_KEYS = (*SCALAR_OVERRIDES, *ROUTE_OVERRIDES)
INPUT_KEYS = {*OVERRIDE_KEYS, 'searchLanguages'}
READ_KEYS = set(SCALAR_OVERRIDES) | {'searchLanguages'} | {key + 'Override' for key in OVERRIDE_KEYS}
SETTINGS_FIELDS = ('searchLanguages '
                   + ' '.join(f'{key} {key}Override' for key in SCALAR_OVERRIDES)
                   + ''.join(f' {key}Override{{{fields}}}' for key, fields in ROUTE_OVERRIDES.items()))


def routing_state(graphql, name):
    """Read one exact target and the inherited route, without projecting defaults into inputs."""
    if name not in ROUTABLE:
        raise ValueError('not a routing target')
    data = graphql('''query($scope:ContentScopeValue!){
        schema:__type(name:"LibrarySettingsInput"){inputFields{name}}
        libraries(facet:$scope){id name facet roots{id path isDefault}
            qualityProfileId requestQualityProfileIds requestQualityProfileDefaultId
            settings{''' + SETTINGS_FIELDS + '''}}
        users{id libraryPermissions{libraryId permissions}}
        indexers{id isEnabled enableInteractiveSearch enableAutoSearch}
        indexerRouting(scope:$scope){''' + INDEXER_ROUTE + '}}', dict(scope=ROUTABLE[name]))
    if {f['name'] for f in data['schema']['inputFields']} != INPUT_KEYS:
        raise ValueError('unexpected LibrarySettingsInput')
    [library] = [row for row in data['libraries'] if row['name'] == name and row['facet'] == ROUTABLE[name]]
    settings = library['settings']
    if set(settings) != READ_KEYS:
        raise ValueError('incomplete library settings')
    # Both routes are stored as maps. Their iteration order is not stable.
    for rows, key in [(settings['indexerRoutingOverride'], 'indexerId'),
                      (settings['downloadClientRoutingOverride'], 'clientId'),
                      (data['indexerRouting'], 'indexerId'), (data['indexers'], 'id')]:
        if rows is not None:
            rows.sort(key=lambda row: row[key])
    grants = {user['id']: sorted(g['permissions']) for user in data['users']
              for g in user['libraryPermissions'] if g['libraryId'] == library['id']}
    return dict(library=library, grants=grants, providers=data['indexers'], facet=data['indexerRouting'])


def _write_route(graphql, before, expected):
    library = expected['library']
    values = dict(libraryId=library['id'], settings=library_overrides(library['settings']))
    try:
        saved = graphql('mutation($input:UpdateLibraryInput!){updateLibrary(input:$input){id}}',
                        dict(input=values))['updateLibrary']
        if saved['id'] != library['id']:
            raise ValueError('wrong library response')
    except Exception as error:
        # A timeout can follow a commit. Observe once, never retry or undo blindly.
        observed = routing_state(graphql, library['name'])
        status = 'expected' if observed == expected else 'unchanged' if observed == before else 'unexpected'
        raise RuntimeError('updateLibrary failed; readback ' + status) from error
    if routing_state(graphql, library['name']) != expected:
        raise RuntimeError('unexpected library readback; do not retry')


def add_indexers(graphql, name, entries):
    """Append enabled automatic providers, retaining every existing route. Return undo receipt or None."""
    before = routing_state(graphql, name)
    current = before['library']['settings']['indexerRoutingOverride']
    inherited_or_explicit = before['facet'] if current is None else current
    routes = {r['indexerId']: r for r in inherited_or_explicit}
    if len(routes) != len(inherited_or_explicit):
        raise ValueError('duplicate existing route')
    automatic = {p['id'] for p in before['providers'] if p['isEnabled'] and p['enableAutoSearch']}
    for entry in entries:
        key = entry['indexerId']
        if (set(entry) != set(INDEXER_ROUTE.split()) or entry['enabled'] is not True
                or key not in automatic or routes.get(key, entry) != entry):
            raise ValueError('invalid or conflicting automatic route')
        routes[key] = deepcopy(entry)
    if len(routes) == len(inherited_or_explicit):
        return None
    expected = deepcopy(before)
    expected['library']['settings']['indexerRoutingOverride'] = [routes[k] for k in sorted(routes)]
    _write_route(graphql, before, expected)
    return dict(before=before, expected=expected)


def rollback_indexers(graphql, receipt):
    """Restore only the original route, including absence, after a full fresh-state match."""
    before = receipt['before']
    current = routing_state(graphql, before['library']['name'])
    if current != receipt['expected']:
        raise ValueError('library changed; refusing rollback')
    restored = deepcopy(current)
    restored['library']['settings']['indexerRoutingOverride'] = before['library']['settings']['indexerRoutingOverride']
    if restored != before:
        raise ValueError('inconsistent rollback receipt')
    _write_route(graphql, current, restored)


class ArgumentParser(argparse.ArgumentParser):
    def error(self, message):
        # argparse's default error echoes untrusted input. CLI errors must not.
        raise ValueError('invalid arguments')


def root_only():
    if os.geteuid() != 0:
        raise ValueError('root required')


def protected_read(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or stat.S_IMODE(info.st_mode) != 0o600:
            raise ValueError('unprotected credential')
        with os.fdopen(os.dup(fd)) as stream:
            return stream.read()
    finally:
        os.close(fd)


def fsync_directory(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def protected_unlink(path):
    Path(path).unlink()
    fsync_directory(Path(path).parent)


def protected_write(path, value):
    path = Path(path)
    if path.exists() or path.is_symlink():
        protected_read(path)
    fd, temporary = tempfile.mkstemp(prefix='.media-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            stream.write(value)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        fsync_directory(path.parent)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def request(url, data=None, headers=None):
    body = None if data is None else json.dumps(data).encode()
    req = urllib.request.Request(url, data=body, headers=headers or {},
                                 method='GET' if data is None else 'POST')
    # Never send a key to a redirect destination or use operator proxy variables.
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    with opener.open(req, timeout=60) as response:
        return json.load(response)


class Scryer:
    def __init__(self, key=None):
        self.key = key

    def graphql(self, query, variables=None):
        headers = {'Content-Type': 'application/json'}
        if self.key:
            headers['Authorization'] = 'Bearer ' + self.key
        payload = request('http://127.0.0.1:8080/graphql',
                          {'query': query, 'variables': variables or {}}, headers)
        if payload.get('errors') or not isinstance(payload.get('data'), dict):
            raise ValueError('Scryer API refused operation')
        return payload['data']

    def mutate(self, field, input_type, value, selection):
        query = ('mutation($input:' + input_type + '!){' + field
                 + '(input:$input){' + selection + '}}')
        return self.graphql(query, {'input': value})[field]

    @classmethod
    def saved(cls):
        identity = json.loads(protected_read(IDENTITY))
        if identity['password_file'] != str(PASSWORD) or identity['username'] != 'admin':
            raise ValueError('invalid identity')
        return cls(identity['api_key'])

    def safe_settings(self):
        result = {}
        for scope in SCOPES:
            result[scope] = self.graphql('query{mediaSettings(scope:' + scope
                + '){renameEnabled importMode libraryPath}}')['mediaSettings']
        result['recycle'] = self.graphql('query{recycleBinSettings{enabled}}')['recycleBinSettings']
        result.update(self.graphql('query{acquisitionSettings{enabled} subtitleSettings{enabled autoDownloadOnImport syncEnabled} pluginAutoUpdateSettings{enabled}}'))
        return result

    def held_settings(self):
        settings = self.safe_settings()
        for scope in SCOPES:
            settings[scope].update(self.graphql('query{mediaSettings(scope:' + scope
                + '){rootFolders{path} setPermissionsLinux nfoWriteOnImport plexmatchWriteOnImport}}')['mediaSettings'])
        settings.update(self.graphql('query{qualityProfileSettings{profiles{id name criteria{allowUpgrades}}} '
            'libraries{id facet roots{path} settings{importMode importModeOverride setPermissionsLinux '
            'setPermissionsLinuxOverride fileChmodOverride folderChmodOverride chownGroupOverride '
            'nfoWriteOnImport nfoWriteOnImportOverride plexmatchWriteOnImport plexmatchWriteOnImportOverride '
            'qualityProfileId qualityProfileIdOverride requestQualityProfileIds}}}'))
        return settings

    def require_held_import(self):
        settings = self.held_settings()
        validate_held_import(settings)
        return settings

    def require_safe(self):
        settings = self.safe_settings()
        if settings['recycle']['enabled'] or any(settings[s]['renameEnabled'] for s in SCOPES):
            raise ValueError('unsafe import settings')
        return settings


def validate_held_import(settings):
    """Fail closed on effective scope/library settings and every stored profile."""
    if (settings['recycle']['enabled'] is not False
            or settings['acquisitionSettings']['enabled'] is not False
            or settings['pluginAutoUpdateSettings']['enabled'] is not False
            or any(settings['subtitleSettings'][field] is not False
                   for field in ('enabled', 'autoDownloadOnImport', 'syncEnabled'))):
        raise ValueError('unheld import workers')
    for scope, path in SCOPES.items():
        media = settings[scope]
        if (media['renameEnabled'] is not False or media['importMode'] != 'HARDLINK_OR_COPY'
                or media['libraryPath'] != path or media['rootFolders'] != [{'path': path}]
                or media['setPermissionsLinux'] is not False or media['nfoWriteOnImport'] is not False
                or media['plexmatchWriteOnImport'] not in (None, False)):
            raise ValueError('unheld media settings')
    profiles = settings['qualityProfileSettings']['profiles']
    profile_ids = {p['id'] for p in profiles}
    if not profiles or any(p['criteria']['allowUpgrades'] is not False for p in profiles):
        raise ValueError('upgrades are not held')
    libraries = settings['libraries']
    if {library['facet'] for library in libraries} != set(SCOPES):
        raise ValueError('missing library scope')
    for library in libraries:
        value = library['settings']
        if (library['roots'] != [{'path': SCOPES[library['facet']]}]
                or value['importMode'] != 'HARDLINK_OR_COPY'
                or value['importModeOverride'] not in (None, 'HARDLINK_OR_COPY')
                or any(value[field] not in (None, False) for field in (
                    'setPermissionsLinux', 'setPermissionsLinuxOverride', 'nfoWriteOnImport',
                    'nfoWriteOnImportOverride', 'plexmatchWriteOnImport', 'plexmatchWriteOnImportOverride'))
                or any(value[field] is not None for field in ('fileChmodOverride', 'folderChmodOverride', 'chownGroupOverride'))
                or value['qualityProfileId'] not in profile_ids
                or (value['qualityProfileIdOverride'] is not None and value['qualityProfileIdOverride'] not in profile_ids)
                or not set(value['requestQualityProfileIds']).issubset(profile_ids)):
            raise ValueError('unheld library override')


class Arr:
    def __init__(self, name):
        self.name = name
        port, config = ARR[name]
        self.base = f'http://127.0.0.1:{port}/api/v3/'
        self.key = (ET.parse(config).getroot().findtext('ApiKey') or '').strip()
        if not self.key:
            raise ValueError('missing source key')

    def get(self, resource, **params):
        return request(self.base + resource + ('?' + urllib.parse.urlencode(params) if params else ''),
                       headers={'X-Api-Key': self.key})

    def pages(self, resource):
        rows, page = [], 1
        while True:
            payload = self.get(resource, page=page, pageSize=1000, sortKey='id', sortDirection='ascending')
            records = payload['records']
            rows.extend(records)
            if len(rows) >= payload['totalRecords']:
                return rows
            if not records:
                raise ValueError('incomplete source pagination')
            page += 1

    def connection(self):
        port = ARR[self.name][0]
        return {'baseUrl': f'http://127.0.0.1:{port}', 'apiKey': self.key}

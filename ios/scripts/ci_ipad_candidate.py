#!/usr/bin/env python3
"""Source-bound, synthetic iPad candidate coverage; never release acceptance."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
EVIDENCE = ROOT / 'build/ipad-candidate'
SIMULATOR_ONLY = ('AssistantPersistenceTests/NativeWorkspaceTransferStoreTests/'
                  'testSimulatorFixtureDoesNotChangeDefaultProtectionRequirement')
SIMULATOR_GUARD = ('DEBUG && targetEnvironment(simulator)',)
# Exact declaration contexts currently compiled by the macOS Debug core job.
# This is a reviewed inventory, not a general Swift conditional evaluator.
CORE_GUARDS = {(), ('canImport(Darwin)',), ('DEBUG',), ('DEBUG && os(macOS)',),
               ('!SKILLS_CORE_SMOKE', 'else:SKILL_AUTHORING_SMOKE')}


def method_guards(source):
    stack, found = [], {}
    for line in source.splitlines():
        directive = re.match(r'^\s*#(if|elseif|else|endif)\b(.*)', line)
        if directive:
            kind, condition = directive.groups()
            if kind == 'if':
                stack.append(condition.strip())
            elif not stack:
                raise ValueError('Unbalanced test declaration guard')
            elif kind == 'endif':
                stack.pop()
            else:
                stack[-1] = kind + ':' + (condition.strip() if kind == 'elseif' else stack[-1])
        method = re.match(r'^    (?:@MainActor )?func (test\w+)\(', line)
        if method:
            name = method.group(1)
            if name in found:
                raise ValueError('Duplicate test declaration: ' + name)
            found[name] = tuple(stack)
    if stack:
        raise ValueError('Unclosed test declaration guard')
    return found


def core_method_slices():
    sources = [('AssistantPersistenceTests', name) for name in (
        'NativeWorkspaceSignedProfileTests', 'NativeWorkspaceProfileJSONTests',
        'NativeWorkspaceProfileCommitGateTests', 'NativeWorkspaceRequestTransportTests',
        'NativeWorkspaceEventsTests', 'NativeWorkspaceDownloadTransportTests',
        'NativeWorkspaceTransferStoreTests', 'NativeWorkspaceContextTests', 'BotNativePairingTests',
        'EncryptedLearningFileTests', 'NativeWorkspaceFiles3TLSInteropTests',
        'NativeWorkspaceDownloadLoopbackTLSTests', 'NativeWorkspaceRequestLoopbackTLSTests')]
    sources += [('AssistantModelsTests', 'ResponsesModelClientTests'),
                ('AssistantSkillsTests', 'SkillAuthoringBridgeTests')]
    slices = {'macos': [], 'simulator': []}
    for target, name in sources:
        source = ROOT / 'Tests' / target / (name + '.swift')
        for method, guards in method_guards(source.read_text()).items():
            selector = f'{target}/{name}/{method}'
            if selector == SIMULATOR_ONLY:
                if guards != SIMULATOR_GUARD:
                    raise ValueError('Simulator-only method guard changed: ' + selector)
                slices['simulator'].append(selector)
            elif guards in CORE_GUARDS:
                slices['macos'].append(selector)
            else:
                raise ValueError('Unreviewed test declaration guard: ' + selector + ' ' + repr(guards))
    if slices['simulator'] != [SIMULATOR_ONLY]:
        raise ValueError('Missing required Simulator-only protection test')
    return slices


def plan():
    platform_slices = core_method_slices()
    target = 'AssistantBrowserIntegrationTests'
    name = 'NativeWorkspaceWebKitAdapterTests'
    source = ROOT / 'Tests' / target / (name + '.swift')
    methods = re.findall(r'^    func (test\w+)\(', source.read_text(), re.M)
    if len(methods) != 22 or len(set(methods)) != 22:
        raise ValueError('Review WK candidate selection when method inventory changes')
    wk = [f'{target}/{name}/{method}' for method in methods]
    wk += [f'{target}/NativeWorkspaceBootstrapDownloadTests/{method}' for method in (
        'testClassicIIFEWaitsForHelloThenDownloadsCSV',
        'testClassicIIFEWaitsForHelloThenPreserves403WithoutHandle')]
    for target, name in (('AssistantPersistenceTests', 'EncryptedLearningFileTests'),
                         ('AssistantPersistenceTests', 'BotNativePairingTests'),
                         ('AssistantSkillsTests', 'BotNativePairingStoreTests'),
                         ('AssistantSkillsTests', 'BotNativeStorageRecoveryTests'),
                         ('AssistantSkillsTests', 'BotNativeChatLifecycleTests'),
                         ('AssistantSkillsTests', 'BotWebEntryTests'),
                         ('AssistantSkillsTests', 'BotWebSelectorTests'),
                         ('AssistantSkillsTests', 'UserProfilePersistenceTests'),
                         ('AssistantPersistenceTests', 'BotServiceTests'),
                         ('AssistantBrowserIntegrationTests', 'BotWebProfileIsolationTests'),
                         ('AssistantBrowserIntegrationTests', 'BotWebMediaLifecycleTests'),
                         ('AssistantBrowserIntegrationTests', 'ModelSetupDelayedFixtureTests')):
        source = ROOT / 'Tests' / target / (name + '.swift')
        wk += [f'{target}/{name}/{method}' for method in
               re.findall(r'^    (?:@MainActor )?func (test\w+)\(', source.read_text(), re.M)]
    wk += ['AssistantBrowserIntegrationTests/ChatStreamingAppTests/testModelFailuresUsePlayWording']
    wk += [f'AssistantModelsTests/ResponsesModelClientTests/{method}' for method in (
        'testMissingMIMEStreamsChunkedEventsAndMetersUsage',
        'testMissingMIMERejectsNonStreamAndMalformedBodies',
        'testMissingMIMEBoundsOpeningBeforeParsingAnyReply',
        'testMissingMIMEStillRequiresTerminalEvent',
        'testExplicitUnsupportedMIMEDoesNotSniffEvenValidEvents',
        'testMissingMIMEDoesNotOverrideHTTPFailure')]
    wk += platform_slices['simulator']
    ui = [f'WoowAssistantUITests/BotNativePairingUITests/{method}' for method in (
        'testDiagnosticsWithoutSyntheticDisablesNativePairingAndStorage',
        'testManualConfirmationCancelDoesNotAddService',
        'testSyntheticCancelThenConfirmPersistsAfterRelaunch',
        'testLinkRequiresConfirmationAndRejectsUnsupportedInvitation',
        'testSyntheticPairingContinuesToNativeChatAndReceivesReply',
        'testLongNativeHistoryKeepsReplyAboveKeyboardAndRestoresLatestAfterRelaunch',
        'testIncomingNativeReplyDoesNotMoveOlderHistoryAndLatestButtonReachesIt')]
    ui += ['WoowAssistantUITests/BotNativePairingUITests/testNativePairingContinuesToWebsiteProfileSelector']
    for name, methods in (
        ('BotWebEntryUITests', ('testEntryFollowsPlayOrderAndWording',
                              'testEntryUsesPlayTraditionalChineseWording',
                              'testEmailSignInRejectsNonHTTPSOriginWithPlayError',
                              'testInvalidPairingLinkShowsPlayErrorAndConsumesInput',
                              'testManualWebsitePairingConfirmationShowsPlayTextAndCancelKeepsRegistryEmpty',
                              'testServiceSheetEntryCanCancelReopenAndUseKeyboard',
                              'testNewPopoverEntryCanCancelReopenAndUseKeyboard')),
        ('PlayVisualAlignmentUITests', ('testAddServiceOpensPlayEntryAndCancelKeepsListEmpty',
                                      'testLegacyWebProfileRequiresExplicitRestoreAndSurvivesRelaunch'))):
        ui += [f'WoowAssistantUITests/{name}/{method}' for method in methods]
    ui += ['WoowAssistantUITests/ChatConversationTitleUITests/testTheFirstReplyNamesTheChatInTheCapsuleAndTheInbox']
    # Keep the real setup lifecycle UI checks bounded with the candidate;
    # the full startup class can exceed its job budget before publishing results.
    ui += [f'WoowAssistantUITests/WoowAssistantUITests/{method}' for method in (
        'testDelayedConnectionAddressAndModelEditsCannotPublishOldResult',
        'testDelayedConnectionBackgroundCannotPublishOldResult',
        'testDelayedConnectionCancelThenRetestCannotPublishOldResult',
        'testDelayedConnectionLeaveCannotPublishOldResultAndLaterSaveWorks',
        'testDelayedConnectionKeyEditCannotPublishOldResultAndLaterPassSaves')]
    for selector in wk + ui:
        target, name, method = selector.split('/')
        source = (ROOT / 'scripts/CheckChatStreamingApp.swift' if name == 'ChatStreamingAppTests'
                  else ROOT / 'Tests' / target / (name + '.swift'))
        if not re.search(r'func\s+' + re.escape(method) + r'\(', source.read_text()):
            raise ValueError('Selected method does not exist: ' + selector)
    return {'source_sha': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
            'scopes': {'wk': wk, 'ui': ui},
            'scope_notes': ['WK uses synthetic native profile and HTTP fixtures.',
                            'Simulator-only transfer protection regression is required on Simulator; the remaining core methods stay required on macOS.',
                            'Website profile isolation uses actual WK local HTML with HTTPS identity, synthetic keys and object reconstruction; no TLS/server login proof.',
                            'Media lifecycle uses actual WK local HTML and native frame metadata with injected system authorization; no OS prompt, real picker, TLS or hardware capture proof.',
                            'Delayed model setup tests use the real setup/probe with a closed manually released client; no network, saved provider or live model proof.',
                            'Website entry cancellation and explicit profile selection use isolated UI fixtures; no real pairing code.',
                            'Native pairing/chat UI uses URLProtocol and the real native model with synthetic service responses.',
                            'Known ChatGPT capability errors are tested with synthetic responses, not the owner account.',
                            'Missing-MIME Responses compatibility runs on iPad Simulator with synthetic URLProtocol bodies.',
                            'No physical device, live HA, signing, product profile or release acceptance.',
                            'Legacy custom-scheme module-loader failures remain outside the classic slice.']}


def completion(expected, summary, log):
    keys = ('totalTestCount', 'passedTests', 'failedTests', 'skippedTests', 'expectedFailures')
    counts = {key: summary.get(key) for key in keys}
    found = {}
    pattern = re.compile(r"Test Case '-\[(\w+)\.(\w+) (test\w+)\]' (passed|failed|skipped) \(")
    for target, name, method, outcome in pattern.findall(log):
        found.setdefault('/'.join((target, name, method)), []).append(outcome)
    verified = (all(type(value) is int and value >= 0 for value in counts.values())
                and summary.get('result') == 'Passed'
                and counts['totalTestCount'] == counts['passedTests'] == len(expected)
                and all(counts[key] == 0 for key in ('failedTests', 'skippedTests', 'expectedFailures'))
                and set(found) == set(expected)
                and all(outcomes == ['passed'] for outcomes in found.values()))
    return {'verified': bool(verified), 'counts': counts, 'completions': found,
            'missing': sorted(set(expected) - set(found)), 'unexpected': sorted(set(found) - set(expected))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['plan', 'filters', 'verify', 'core-verify'])
    parser.add_argument('--scope', choices=['wk', 'ui'])
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    current = plan()
    if args.command == 'core-verify':
        required = core_method_slices()['macos']
        text = (EVIDENCE / 'swift-tests.log').read_text(errors='replace')
        found = {}
        pattern = re.compile(r"Test Case '-\[(\w+)\.(\w+) (test\w+)\]' (passed|failed|skipped) \(")
        for target, name, method, outcome in pattern.findall(text):
            found.setdefault('/'.join((target, name, method)), []).append(outcome)
        report = {'source_sha': current['source_sha'], 'required_count': len(required),
                  'observed_count': len(found), 'completions': found,
                  'missing': sorted(set(required) - set(found)),
                  'nonpassing_or_repeated': sorted(key for key, values in found.items() if values != ['passed'])}
        report['verified'] = not report['missing'] and not report['nonpassing_or_repeated']
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, indent=2) + '\n')
        print(json.dumps({key: value for key, value in report.items() if key != 'completions'}, sort_keys=True))
        if not report['verified']:
            raise SystemExit(1)
        return
    if args.command == 'filters':
        for selector in current['scopes'][args.scope]:
            print('-only-testing:' + selector)
        return
    report = current
    if args.command == 'verify':
        statuses = {key: os.environ.get(key) for key in ('BUILD_OUTCOME', 'SIMULATOR_OUTCOME', 'WK_OUTCOME', 'UI_OUTCOME')}
        report = {'source_sha': current['source_sha'], 'outcomes': statuses, 'scopes': {}}
        saved = json.loads((EVIDENCE / 'plan.json').read_text())
        for scope, expected in current['scopes'].items():
            summary_path = EVIDENCE / (scope + '-summary.json')
            log_path = EVIDENCE / (scope + '.log')
            summary = json.loads(summary_path.read_text()) if summary_path.is_file() else {}
            report['scopes'][scope] = completion(expected, summary, log_path.read_text(errors='replace') if log_path.is_file() else '')
        report['verified'] = (saved == current and all(value == 'success' for value in statuses.values())
                              and all(value['verified'] for value in report['scopes'].values()))
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, sort_keys=True))
    if args.command == 'verify' and not report['verified']:
        raise SystemExit(1)


if __name__ == '__main__':
    main()

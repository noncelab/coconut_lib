@Tags(['unit'])
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:coconut_lib/coconut_lib.dart';
import 'package:test/test.dart';

import '../../fixtures/test_fixtures.dart';

void main() {
  group('Psbt', () {
    late Psbt unsignedPsbt;
    late Psbt signedPsbt;
    late SingleSignatureVault vault;
    setUp(() {
      unsignedPsbt = PsbtFixture.p2wpkhUnsigned();
      signedPsbt = PsbtFixture.p2wpkhSigned();
      vault = PayjoinFixture.ourVault();
    });
    group('fee', () {
      test('Get final fee', () {
        expect(signedPsbt.fee, 423);
      });

      test('payjoin: counts every input amount', () {
        expect(PayjoinFixture.senderProposal().fee, 1000);
      });

      test('payjoin: fails clearly without every witness UTXO', () {
        final Map<String, dynamic> keyMap =
            PayjoinFixture.senderProposal().toKeyMap();
        keyMap['inputs'][1].remove('01');

        expect(
            () => Psbt.fromMap(keyMap).fee,
            throwsA(isA<PsbtException>()
                .having((e) => e.code, 'code', PsbtErrorCode.missingMetadata)
                .having((e) => e.inputIndex, 'inputIndex', 1)));
      });
    });
    group('sendingAmount', () {
      test('Get sending amount except fee and change', () {
        expect(signedPsbt.sendingAmount(WalletFixture.p2wpkhVault()), 15000);
      });
    });
    group('addressType', () {
      test('Resolve address type from psbt input fields', () {
        expect(unsignedPsbt.addressType, AddressType.p2wpkh);
      });

      test('payjoin: skips a leading foreign input', () {
        expect(
            PayjoinFixture.receiverProposal().addressType, AddressType.p2wpkh);
      });

      // A fresh copy: toKeyMap returns the PSBT's own map.
      Map<String, dynamic> keyMapOf(Psbt psbt) =>
          Psbt.parse(psbt.serialize()).toKeyMap();
      Psbt rebuild(Map<String, dynamic> keyMap) =>
          Psbt.parse(Psbt.fromMap(keyMap).serialize());

      test(
          'payjoin: prefers an unfinalized input over a finalized one with derivations',
          () {
        // Give the finalized leading input a Taproot derivation, as another
        // signer's metadata may leave it, ahead of our unfinalized P2WPKH input.
        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        final Map<String, String> taprootInput = Map<String, String>.from(
            Psbt.fromTransaction(
                    Transaction.forSinglePayment(
                        [PayjoinFixture.ownedUtxo(taproot, 0)],
                        UtxoFixture.receiveAddress,
                        '${taproot.derivationPath}/1/0',
                        1000,
                        1,
                        taproot),
                    taproot)
                .toKeyMap()['inputs'][0]);
        final Map<String, dynamic> keyMap =
            keyMapOf(PayjoinFixture.receiverProposal());
        (keyMap['inputs'][0] as Map<String, String>).addAll({
          for (final MapEntry<String, String> entry in taprootInput.entries)
            if (entry.key.startsWith('16')) entry.key: entry.value
        });
        final Psbt psbt = rebuild(keyMap);

        expect(psbt.inputs[0].isFinalized, isTrue);
        expect(psbt.inputs[0].tapBip32Derivation, isNotNull);
        expect(psbt.inputs[2].isFinalized, isFalse);
        expect(psbt.addressType, AddressType.p2wpkh);
      });

      test(
          'payjoin: falls back to a finalized input when every input is finalized',
          () {
        final Map<String, dynamic> keyMap =
            keyMapOf(PayjoinFixture.receiverProposal());
        keyMap['inputs'][2]['08'] = keyMap['inputs'][0]['08'];
        final Psbt psbt = rebuild(keyMap);

        expect(psbt.inputs.every((input) => input.isFinalized), isTrue);
        expect(psbt.addressType, AddressType.p2wpkh);
      });

      test('payjoin: is null when no input carries derivations', () {
        final Map<String, dynamic> keyMap =
            keyMapOf(PayjoinFixture.receiverProposal());
        (keyMap['inputs'][2] as Map<String, String>)
            .removeWhere((key, _) => key.startsWith('06'));
        final Psbt psbt = rebuild(keyMap);

        expect(psbt.inputs[2].bip32Derivation, isNull);
        expect(psbt.addressType, isNull);
      });

      test('payjoin: reads a Taproot input behind a foreign P2WPKH input', () {
        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        final Psbt psbt = PayjoinFixture.build(taproot,
            inputs: [
              PayjoinFixture.foreignInput(
                  PayjoinFixture.counterpartyVault(), 0),
              OwnedInput(PayjoinFixture.ownedUtxo(taproot, 0)),
            ],
            outputs: [
              OwnedOutput(150000, '${taproot.derivationPath}/0/3'),
              ForeignOutput(49000, UtxoFixture.receiveAddress),
            ],
            globalsFrom: taproot);

        expect(psbt.inputs[0].bip32Derivation, isNull);
        expect(psbt.addressType, AddressType.p2tr);
      });

      test('payjoin: throws when there are no inputs', () {
        final Psbt psbt = rebuild(keyMapOf(PayjoinFixture.receiverProposal()));
        psbt.inputs.clear();

        expect(() => psbt.addressType, throwsException);
      });
    });

    group('wallet', () {
      test('identifies owned outputs after parsing', () {
        final wallet = WalletFixture.p2wpkhVault();

        final parsed = Psbt.parse(unsignedPsbt.serialize());

        expect(parsed.outputs[0].isOwnedBy(wallet), false);
        expect(parsed.outputs[1].isOwnedBy(wallet), true);
      });

      test('does not identify outputs owned by another wallet', () {
        final otherWallet =
            WalletFixture.p2wpkhVault(passphrase: 'another wallet');

        final parsed = Psbt.parse(unsignedPsbt.serialize());

        expect(parsed.outputs.every((output) => !output.isOwnedBy(otherWallet)),
            true);
      });

      test('identifies multisig and taproot owned outputs', () {
        final multisigPsbt = PsbtFixture.p2wshUnsigned();
        final taprootPsbt = PsbtFixture.p2trKeyPathUnsigned();

        final multisigWallet = WalletFixture.p2wshVault();
        final taprootWallet = WalletFixture.p2trKeyPathVault();

        expect(multisigPsbt.outputs[0].isOwnedBy(multisigWallet), false);
        expect(multisigPsbt.outputs[1].isOwnedBy(multisigWallet), true);
        expect(taprootPsbt.outputs[0].isOwnedBy(taprootWallet), false);
        expect(taprootPsbt.outputs[1].isOwnedBy(taprootWallet), true);
      });

      test('uses BIP-371 output derivations for taproot change', () {
        final taprootWallet = WalletFixture.p2trKeyPathVault();
        final taprootPsbt = PsbtFixture.p2trKeyPathUnsigned();
        final Map<String, dynamic> outputMap =
            taprootPsbt.toKeyMap()['outputs'][1];

        expect(outputMap.keys.any((key) => key.startsWith('07')), true);
        expect(outputMap.keys.any((key) => key.startsWith('02')), false);
        expect(taprootPsbt.outputs[1].bip32Derivations, isEmpty);
        expect(taprootPsbt.outputs[1].tapBip32Derivations, hasLength(1));
        expect(taprootPsbt.outputs[1].tapBip32Derivations.single.publicKey,
            hasLength(64));
        expect(taprootPsbt.outputs[1].tapBip32Derivations.single.leafHashes,
            isEmpty);

        final reparsed = Psbt.parse(taprootPsbt.serialize());
        expect(reparsed.outputs[1].isChange(taprootWallet), true);
      });

      test('preserves taproot output leaf hashes for script policies', () {
        final taprootWallet = WalletFixture.p2trPolicyVault();
        final transaction = Transaction.forSinglePayment(
            UtxoFixture.taprootList(count: 1),
            taprootWallet.getAddress(1),
            '${taprootWallet.derivationPath}/1/1',
            15000,
            3,
            taprootWallet);

        final psbt = Psbt.fromTransaction(transaction, taprootWallet);
        final reparsed = Psbt.parse(psbt.serialize());
        final derivations = reparsed.outputs[1].tapBip32Derivations;

        expect(derivations, hasLength(3));
        expect(
            derivations.where((derivation) =>
                derivation.leafHashes.length == 1 &&
                derivation.leafHashes.single.length == 64),
            hasLength(3));
        expect(reparsed.outputs[1].isChange(taprootWallet), true);
      });

      test('requires a wallet when checking ownership and change', () {
        final parsed = Psbt.parse(unsignedPsbt.serialize());
        final wallet = WalletFixture.p2wpkhVault();

        expect(parsed.outputs[1].isOwnedBy(wallet), true);
        expect(parsed.outputs[1].isChange(wallet), true);
      });
    });

    group('matchesVault', () {
      test('Check if psbt is for single signature vault', () {
        SingleSignatureVault vault = WalletFixture.p2wpkhVault();
        expect(unsignedPsbt.matchesVault(vault), true);
        expect(
            unsignedPsbt
                .matchesVault(WalletFixture.p2wpkhVault(passphrase: 'Z')),
            false);
      });
      test('Check if psbt is for multisignature vault', () {
        MultisignatureVault vault = WalletFixture.p2wshVault();
        expect(PsbtFixture.p2wshUnsigned().matchesVault(vault), true);
        final vault1 = WalletFixture.p2wpkhVault(passphrase: 'A');
        final vault2 = WalletFixture.p2wpkhVault(passphrase: 'B');
        final vault3 = WalletFixture.p2wpkhVault(passphrase: 'C');

        KeyStore keyStore1 =
            KeyStore.fromSeed(vault1.keyStore.seed, AddressType.p2wsh);
        KeyStore keyStore2 =
            KeyStore.fromSeed(vault2.keyStore.seed, AddressType.p2wsh);
        KeyStore keyStore3 =
            KeyStore.fromSeed(vault3.keyStore.seed, AddressType.p2wsh);

        MultisignatureVault targetVault1 = MultisignatureVault.fromKeyStoreList(
            [keyStore1, keyStore2, keyStore3], 3);
        MultisignatureVault targetVault2 =
            MultisignatureVault.fromKeyStoreList([keyStore1, keyStore2], 2);

        expect(PsbtFixture.p2wshUnsigned().matchesVault(targetVault1), false);
        expect(PsbtFixture.p2wshUnsigned().matchesVault(targetVault2), false);
      });
      test('Accepts a single signature psbt without global xpubs', () {
        // PSBT_GLOBAL_XPUB is optional; BlueWallet and others leave it out.
        final SingleSignatureVault vault = WalletFixture.p2wpkhVault();
        final Psbt psbt = _withoutGlobalXpubs(PsbtFixture.p2wpkhUnsigned());

        expect(psbt.globalExtendedPublicKeyList, isEmpty);
        expect(psbt.matchesVault(vault), true);
      });

      test('Rejects another vault when global xpubs are absent', () {
        // Ownership then rests entirely on the per-input derivation checks,
        // which re-derive keys and scripts from the vault itself.
        final Psbt psbt = _withoutGlobalXpubs(PsbtFixture.p2wpkhUnsigned());

        expect(psbt.matchesVault(WalletFixture.p2wpkhVault(passphrase: 'Z')),
            false);
      });

      test('Accepts a multisignature psbt without global xpubs', () {
        final MultisignatureVault vault = WalletFixture.p2wshVault();
        final Psbt psbt = _withoutGlobalXpubs(PsbtFixture.p2wshUnsigned());

        expect(psbt.globalExtendedPublicKeyList, isEmpty);
        expect(psbt.matchesVault(vault), true);
      });

      test('Rejects another multisignature vault without global xpubs', () {
        final Psbt psbt = _withoutGlobalXpubs(PsbtFixture.p2wshUnsigned());
        final List<KeyStore> keyStores = ['A', 'B', 'C']
            .map((passphrase) => KeyStore.fromSeed(
                WalletFixture.p2wpkhVault(passphrase: passphrase).keyStore.seed,
                AddressType.p2wsh))
            .toList();

        // Same signers, different threshold, and a smaller signer set.
        expect(
            psbt.matchesVault(
                MultisignatureVault.fromKeyStoreList(keyStores, 3)),
            false);
        expect(
            psbt.matchesVault(MultisignatureVault.fromKeyStoreList(
                keyStores.sublist(0, 2), 2)),
            false);
      });

      test('Still rejects a psbt whose global xpubs do not match', () {
        // The checks are skipped only when the field is absent, never when it
        // is present and wrong.
        final Psbt psbt = PsbtFixture.p2wpkhUnsigned();

        expect(psbt.globalExtendedPublicKeyList, isNotEmpty);
        expect(psbt.matchesVault(WalletFixture.p2wpkhVault(passphrase: 'Z')),
            false);
      });

      test('Taproot still requires global xpubs', () {
        // Deliberate asymmetry: only the single signature and multisignature
        // branches fall back to per-input checks. Coconut always writes the
        // field for Taproot policy wallets, so nothing needs the fallback.
        final TaprootVault vault = WalletFixture.p2trPolicyVault();
        final Utxo utxo = Utxo(
            '3a371051041b93e19c268a5080a2a98c01e4f281621d39791faeeff61e9208c0',
            1,
            21000,
            "m/86'/1'/0'/0/0");
        final Transaction tx = Transaction.forSinglePayment([utxo],
            UtxoFixture.receiveAddress, "m/86'/1'/0'/1/0", 20000, 1, vault);
        final Psbt psbt = Psbt.fromTransaction(tx, vault);

        expect(psbt.matchesVault(vault), true);
        expect(_withoutGlobalXpubs(psbt).matchesVault(vault), false);
      });

      test('Rejects a foreign witness utxo when global xpubs are absent', () {
        // The derivation still names this vault's fingerprint, path and public
        // key, so the signer check passes. Only the witness UTXO is swapped for
        // a foreign script, which leaves the scriptPubKey comparison in
        // validateSingleSignaturePolicy as the one thing standing in the way.
        final SingleSignatureVault vault = WalletFixture.p2wpkhVault();
        final SingleSignatureVault attacker =
            WalletFixture.p2wpkhVault(passphrase: 'attacker');
        final Psbt psbt = _withForeignWitnessUtxo(
            _withoutGlobalXpubs(PsbtFixture.p2wpkhUnsigned()),
            attacker.getAddress(0));

        expect(psbt.globalExtendedPublicKeyList, isEmpty);
        expect(psbt.inputs[0].bip32Derivation!.single.masterFingerprint,
            vault.keyStore.masterFingerprint);
        expect(psbt.matchesVault(vault), false);
      });

      test('Check if psbt is for taproot vault', () {
        KeyStore keyStore1 = KeyStore.fromSeed(
            Seed.fromMnemonic(
                utf8.encode(
                    'machine crack daughter fish credit glare raven fever tunnel delay fish record'),
                passphrase: utf8.encode('A')),
            AddressType.p2tr);
        KeyStore keyStore2 = KeyStore.fromSeed(
            Seed.fromMnemonic(
                utf8.encode(
                    'machine crack daughter fish credit glare raven fever tunnel delay fish record'),
                passphrase: utf8.encode('B')),
            AddressType.p2tr);
        TaprootVault childSingleVault =
            WalletFixture.beneficiaryVault(passphrase: 'C');
        Policy policy1 = InheritancePolicy.fromDescriptorAndLocktime(
            childSingleVault.descriptor, 1767225600);
        Policy policy2 = InheritancePolicy.fromDescriptorAndLocktime(
            WalletFixture.beneficiaryVault(passphrase: 'P2').descriptor,
            1767225600);
        Policy policy3 = InheritancePolicy.fromDescriptorAndLocktime(
            WalletFixture.beneficiaryVault(passphrase: 'P3').descriptor,
            1767225600);
        TaprootVault vault = TaprootVault.fromKeyStoreList(
            [keyStore1, keyStore2], [policy1, policy2, policy3]);
        int addressIndex = 1;
        Utxo utxo = Utxo(
            '3a371051041b93e19c268a5080a2a98c01e4f281621d39791faeeff61e9208c0',
            1,
            21000,
            "m/86'/1'/0'/0/$addressIndex");

        Transaction tx = Transaction.forSinglePayment([utxo],
            UtxoFixture.receiveAddress, "m/86'/1'/0'/1/0", 20000, 1, vault);
        TaprootVault childVault =
            TaprootVault.fromCoordinatorBsms(vault.getCoordinatorBsms());
        childVault.bindSeedToBeneficiaryKeyStore(
            childSingleVault.keyStoreList[0].seed);
        tx.setPolicy(childVault.getSpendablePolicy());
        Psbt unsignedPsbt = Psbt.fromTransaction(tx, vault);
        expect(unsignedPsbt.matchesVault(vault), true);
        expect(unsignedPsbt.matchesVault(childVault), true);
        TaprootVault targetVault = TaprootVault.fromKeyStoreList(
            [keyStore1, keyStore2], [policy1, policy2]);
        expect(unsignedPsbt.matchesVault(targetVault), false);
      });

      test('matches only the single signature vault that owns the key', () {
        final SingleSignatureVault vaultA = WalletFixture.p2wpkhVault();
        final SingleSignatureVault vaultB =
            WalletFixture.p2wpkhVault(passphrase: 'vaultB');

        final Transaction txForA = Transaction.forSinglePayment(
            UtxoFixture.list(count: 1),
            vaultA.getAddress(1),
            '${vaultA.derivationPath}/1/1',
            15000,
            3,
            vaultA);
        final Psbt psbtForVaultA = Psbt.fromTransaction(txForA, vaultA);

        expect(psbtForVaultA.matchesVault(vaultA), isTrue);
        expect(psbtForVaultA.matchesVault(vaultB), isFalse);
      });

      test(
          'distinguishes multisig vaults with same keys but different required signers',
          () {
        final SingleSignatureVault signerA =
            WalletFixture.p2wpkhVault(passphrase: 'A');
        final SingleSignatureVault signerB =
            WalletFixture.p2wpkhVault(passphrase: 'B');
        final SingleSignatureVault signerC =
            WalletFixture.p2wpkhVault(passphrase: 'C');

        final KeyStore keyStoreA =
            KeyStore.fromSeed(signerA.keyStore.seed, AddressType.p2wsh);
        final KeyStore keyStoreB =
            KeyStore.fromSeed(signerB.keyStore.seed, AddressType.p2wsh);
        final KeyStore keyStoreC =
            KeyStore.fromSeed(signerC.keyStore.seed, AddressType.p2wsh);
        final List<KeyStore> keyStores = [keyStoreA, keyStoreB, keyStoreC];

        final MultisignatureVault vault2Of3 =
            MultisignatureVault.fromKeyStoreList(keyStores, 2);
        final MultisignatureVault vault3Of3 =
            MultisignatureVault.fromKeyStoreList(keyStores, 3);

        final Transaction txFor2Of3 = Transaction.forSinglePayment(
            UtxoFixture.list(
                count: 1, derivationPath: "${vault2Of3.derivationPath}/0/0"),
            vault2Of3.getAddress(1),
            '${vault2Of3.derivationPath}/1/1',
            15000,
            3,
            vault2Of3);
        final Psbt psbtFor2Of3 = Psbt.fromTransaction(txFor2Of3, vault2Of3);

        final Transaction txFor3Of3 = Transaction.forSinglePayment(
            UtxoFixture.list(
                count: 1, derivationPath: "${vault3Of3.derivationPath}/0/0"),
            vault3Of3.getAddress(1),
            '${vault3Of3.derivationPath}/1/1',
            15000,
            3,
            vault3Of3);
        final Psbt psbtFor3Of3 = Psbt.fromTransaction(txFor3Of3, vault3Of3);

        expect(psbtFor2Of3.matchesVault(vault2Of3), isTrue);
        expect(psbtFor2Of3.matchesVault(vault3Of3), isFalse);
        expect(psbtFor3Of3.matchesVault(vault2Of3), isFalse);
        expect(psbtFor3Of3.matchesVault(vault3Of3), isTrue);
      });

      test('matches only the exact taproot vault parent and child key set', () {
        final KeyStore parentA1 = KeyStore.fromSeed(
            Seed.fromMnemonic(
                utf8.encode(
                    'machine crack daughter fish credit glare raven fever tunnel delay fish record'),
                passphrase: utf8.encode('parentA1')),
            AddressType.p2tr);
        final KeyStore parentA2 = KeyStore.fromSeed(
            Seed.fromMnemonic(
                utf8.encode(
                    'machine crack daughter fish credit glare raven fever tunnel delay fish record'),
                passphrase: utf8.encode('parentA2')),
            AddressType.p2tr);
        final TaprootVault childA =
            WalletFixture.beneficiaryVault(passphrase: 'childA');
        final Policy childPolicyA = InheritancePolicy.fromDescriptorAndLocktime(
            childA.descriptor, 1767225600);
        final TaprootVault vaultA =
            TaprootVault.fromKeyStoreList([parentA1, parentA2], [childPolicyA]);
        final TaprootVault vaultB =
            TaprootVault.fromKeyStoreList([parentA1], [childPolicyA]);

        const int addressIndex = 0;
        final Utxo utxo = Utxo(
            '0b5b43a8a09f1021bac4f4357c2808043b409231b42fc0143050ac37668a984b',
            0,
            21000,
            "m/86'/1'/0'/0/$addressIndex");
        final Transaction txForA = Transaction.forSinglePayment([utxo],
            UtxoFixture.receiveAddress, "m/86'/1'/0'/1/0", 20000, 1, vaultA);
        final Psbt psbtForVaultA = Psbt.fromTransaction(txForA, vaultA);
        final Transaction txForB = Transaction.forSinglePayment([utxo],
            UtxoFixture.receiveAddress, "m/86'/1'/0'/1/0", 20000, 1, vaultB);
        final Psbt psbtForVaultB = Psbt.fromTransaction(txForB, vaultB);

        expect(psbtForVaultA.matchesVault(vaultA), isTrue);
        expect(psbtForVaultA.matchesVault(vaultB), isFalse);
        expect(psbtForVaultB.matchesVault(vaultA), isFalse);
        expect(psbtForVaultB.matchesVault(vaultB), isTrue);
      });

      test('only beneficiary locktime diff of taproot wallets', () {
        final KeyStore parentA1 = KeyStore.fromSeed(
            Seed.fromMnemonic(
                utf8.encode(
                    'machine crack daughter fish credit glare raven fever tunnel delay fish record'),
                passphrase: utf8.encode('parentA1')),
            AddressType.p2tr);
        final KeyStore parentA2 = KeyStore.fromSeed(
            Seed.fromMnemonic(
                utf8.encode(
                    'machine crack daughter fish credit glare raven fever tunnel delay fish record'),
                passphrase: utf8.encode('parentA2')),
            AddressType.p2tr);
        final TaprootVault childA =
            WalletFixture.beneficiaryVault(passphrase: 'childA');
        final Policy childPolicyA = InheritancePolicy.fromDescriptorAndLocktime(
            childA.descriptor, 1767225600);
        final Policy childPolicyB = InheritancePolicy.fromDescriptorAndLocktime(
            childA.descriptor, 1767225601);
        final TaprootVault vaultA =
            TaprootVault.fromKeyStoreList([parentA1, parentA2], [childPolicyA]);
        final TaprootVault vaultB =
            TaprootVault.fromKeyStoreList([parentA1, parentA2], [childPolicyB]);

        const int addressIndex = 0;
        final Utxo utxo = Utxo(
            '0b5b43a8a09f1021bac4f4357c2808043b409231b42fc0143050ac37668a984b',
            0,
            21000,
            "m/86'/1'/0'/0/$addressIndex");
        final Transaction txForA = Transaction.forSinglePayment([utxo],
            UtxoFixture.receiveAddress, "m/86'/1'/0'/1/0", 20000, 1, vaultA);
        final Transaction txForB = Transaction.forSinglePayment([utxo],
            UtxoFixture.receiveAddress, "m/86'/1'/0'/1/0", 20000, 1, vaultB);

        final Psbt psbtForVaultA = Psbt.fromTransaction(txForA, vaultA);
        final Psbt psbtForVaultB = Psbt.fromTransaction(txForB, vaultB);

        expect(psbtForVaultA.matchesVault(vaultA), isTrue);
        expect(psbtForVaultA.matchesVault(vaultB), isFalse);
        expect(psbtForVaultB.matchesVault(vaultA), isFalse);
        expect(psbtForVaultB.matchesVault(vaultB), isTrue);
      });

      test(
          'payjoin: is false for foreign inputs by default and true when allowed',
          () {
        for (final Psbt psbt in [
          PayjoinFixture.senderProposal(),
          PayjoinFixture.receiverProposal()
        ]) {
          expect(psbt.matchesVault(vault), isFalse);
          expect(psbt.matchesVault(vault, allowFinalizedForeignInputs: true),
              isTrue);
        }
      });

      test('payjoin: ignores the counterparty xpub and identifier when allowed',
          () {
        final SingleSignatureVault counterparty =
            PayjoinFixture.counterpartyVault();
        final Psbt psbt = PayjoinFixture.build(vault,
            inputs: [
              PayjoinFixture.foreignInput(counterparty, 0),
              OwnedInput(PayjoinFixture.ownedUtxo(vault, 0)),
            ],
            outputs: [
              OwnedOutput(150000, '${vault.derivationPath}/0/3'),
            ],
            globalsFrom: counterparty);

        expect(psbt.isFromCoconut, isTrue);
        expect(psbt.matchesVault(vault), isFalse);
        expect(psbt.matchesVault(vault, allowFinalizedForeignInputs: true),
            isTrue);
      });

      test('payjoin: accepts finalized foreign inputs only when allowed', () {
        final MultisignatureVault multisig = WalletFixture.p2wshVault();
        final Psbt psbt = _payjoinMultisigProposal(multisig);
        expect(psbt.matchesVault(multisig), isFalse);
        expect(psbt.matchesVault(multisig, allowFinalizedForeignInputs: true),
            isTrue);
      });

      test('payjoin: ignores the global xpubs when allowed', () {
        final MultisignatureVault multisig = WalletFixture.p2wshVault();
        // Only our input, but the PSBT carries another wallet's global xpub.
        final Psbt otherGlobals = PayjoinFixture.build(multisig,
            inputs: [OwnedInput(PayjoinFixture.ownedUtxo(multisig, 0))],
            outputs: [OwnedOutput(150000, '${multisig.derivationPath}/0/3')],
            globalsFrom: PayjoinFixture.counterpartyVault());

        expect(otherGlobals.matchesVault(multisig), isFalse);
        expect(
            otherGlobals.matchesVault(multisig,
                allowFinalizedForeignInputs: true),
            isTrue);
      });

      test('payjoin: accepts finalized foreign inputs only when allowed', () {
        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        final Psbt psbt = _payjoinTaprootProposal(taproot);
        expect(psbt.matchesVault(taproot), isFalse);
        expect(psbt.matchesVault(taproot, allowFinalizedForeignInputs: true),
            isTrue);
      });

      test('payjoin: ignores the global xpubs when allowed', () {
        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        // Only our input, but the PSBT carries another wallet's global xpub.
        final Psbt otherGlobals = PayjoinFixture.build(taproot,
            inputs: [OwnedInput(PayjoinFixture.ownedUtxo(taproot, 0))],
            outputs: [OwnedOutput(150000, '${taproot.derivationPath}/0/3')],
            globalsFrom: PayjoinFixture.taprootCounterpartyVault());

        expect(otherGlobals.matchesVault(taproot), isFalse);
        expect(
            otherGlobals.matchesVault(taproot,
                allowFinalizedForeignInputs: true),
            isTrue);
      });
    });
    group('serialize', () {
      test('Get base64 psbt', () {
        final String unsignedSerialized = unsignedPsbt.serialize();
        final String signedSerialized = signedPsbt.serialize();
        expect(Psbt.parse(unsignedSerialized).serialize(), unsignedSerialized);
        expect(Psbt.parse(signedSerialized).serialize(), signedSerialized);
      });
    });
    group('toKeyMap', () {
      test('Get key map', () {
        Map<String, dynamic> psbtMap = unsignedPsbt.toKeyMap();
        String input0 =
            '{"01": "a086010000000000160014b54542413855bca0894e855b7858cd07bca87b80", "03": "01000000", "060246c18ea7c5624b87e5f65a60842c9a22b27ae7e3630a95abeb35455259761824": "98C7D7745400008001000080000000800000000000000000"}';
        expect(psbtMap['inputs'][0], jsonDecode(input0));
      });
    });

    group('Psbt.fromTransaction', () {
      test('Generate psbt from transaction object (single sig)', () {
        SingleSignatureVault vault = WalletFixture.p2wpkhVault();
        Transaction tx = Transaction.forSinglePayment(
            UtxoFixture.list(count: 1),
            vault.getAddress(1),
            '${vault.derivationPath}/1/1',
            15000,
            3,
            vault);
        Psbt psbt = Psbt.fromTransaction(tx, vault);
        expect(psbt.serialize(), unsignedPsbt.serialize());
      });

      test('Generate psbt from transaction object (multisig)', () {
        MultisignatureVault vault = WalletFixture.p2wshVault();
        Transaction tx = Transaction.forSinglePayment(
            UtxoFixture.list(
                count: 1, derivationPath: '${vault.derivationPath}/0/0'),
            vault.getAddress(1),
            '${vault.derivationPath}/1/1',
            15000,
            3,
            vault);
        Psbt psbt = Psbt.fromTransaction(tx, vault);
        final String serialized = psbt.serialize();
        expect(Psbt.parse(serialized).serialize(), serialized);
      });

      test('rejects a transaction input and UTXO count mismatch', () {
        final SingleSignatureVault vault = WalletFixture.p2wpkhVault();
        final Transaction tx = Transaction.forSinglePayment(
            UtxoFixture.list(count: 1),
            vault.getAddress(1),
            '${vault.derivationPath}/1/1',
            15000,
            3,
            vault);
        tx.utxoList.add(tx.utxoList.single);

        expect(
            () => Psbt.fromTransaction(tx, vault),
            throwsA(isA<PsbtException>().having((error) => error.code, 'code',
                PsbtErrorCode.transactionInputMismatch)));
      });

      test('rejects a UTXO with a different output index', () {
        final SingleSignatureVault vault = WalletFixture.p2wpkhVault();
        final Transaction tx = Transaction.forSinglePayment(
            UtxoFixture.list(count: 1),
            vault.getAddress(1),
            '${vault.derivationPath}/1/1',
            15000,
            3,
            vault);
        final Utxo original = tx.utxoList.single;
        tx.utxoList[0] = Utxo(original.transactionHash, original.index + 1,
            original.amount, original.derivationPath);

        expect(
            () => Psbt.fromTransaction(tx, vault),
            throwsA(isA<PsbtException>()
                .having(
                    (error) => error.code, 'code', PsbtErrorCode.utxoMismatch)
                .having((error) => error.inputIndex, 'inputIndex', 0)));
      });

      test('rejects duplicate input outpoints', () {
        final SingleSignatureVault vault = WalletFixture.p2wpkhVault();
        final Utxo utxo = UtxoFixture.list(count: 1).single;
        final Transaction tx = Transaction.forSinglePayment(
            [utxo, utxo],
            vault.getAddress(1),
            '${vault.derivationPath}/1/1',
            15000,
            3,
            vault);

        expect(
            () => Psbt.fromTransaction(tx, vault),
            throwsA(isA<PsbtException>()
                .having(
                    (error) => error.code, 'code', PsbtErrorCode.duplicateUtxo)
                .having((error) => error.inputIndex, 'inputIndex', 1)));
      });
    });
    group('Psbt.parse', () {
      test('Reject malformed PSBT lengths and trailing data', () {
        expect(() => Psbt.parse(base64Encode([0x70, 0x73])),
            throwsFormatException);
        expect(
            () =>
                Psbt.parse(base64Encode([0x70, 0x73, 0x62, 0x74, 0xff, 0xfd])),
            throwsFormatException);
        expect(
            () => Psbt.parse(
                base64Encode([0x70, 0x73, 0x62, 0x74, 0xff, 0x02, 0x00])),
            throwsFormatException);

        final bytes = base64Decode(unsignedPsbt.serialize());
        expect(() => Psbt.parse(base64Encode([...bytes, 0x01])),
            throwsFormatException);
      });

      test('Generate psbt from base64 1', () {
        Psbt psbt = Psbt.parse(unsignedPsbt.serialize());
        expect(psbt.serialize(), unsignedPsbt.serialize());
      });
      test('Generate psbt from base64 2', () {
        String genPsbt =
            'cHNidP8BAHECAAAAAWUg7t4pxeA0A2pGGYAUkmjiY/7YpbjlJ+rYhiEj45BrAQAAAAD+////Ak4EAAAAAAAAFgAUc/eqTbaEfqsnxZIU9u1yVGJ+feDBJgAAAAAAABYAFI/e1ckmFCiom0RpZFOnYL+LGj00AAAAACIBAoVTlNWX9SGtm5cFiwwI8Wa3/ghN1Rcn5sFq/HiYIljOEHdHvlRUAACAAQAAgAAAAIAAAQDeAgAAAAABAbOIzj00k4UxHYxukCF+IGpm0wrLGRNpFFd5wnAKSj2FAAAAAAD9////AiPnFBIAAAAAFgAUydEYuAChkfMw6AXd43kGvY9wOo8ELQAAAAAAABYAFMsyXCmsHZ+cVqt3x/ZZ9qMEp70CAkcwRAIgbDLOfc52CI/bgcNruhEK5K3Tjs6/964Dw2MIKToN+XkCID943pnpCRlb8KgUllCu1TPrq2HJi+TWrbiGRj3VUOP/ASECx4cRBpF4/xfXe+U6es7busrE2sopPkLGH3MDNiEI/SJlBSsAAQEfBC0AAAAAAAAWABTLMlwprB2fnFard8f2WfajBKe9AiIGAzsEkr9cCgIipVzeoEzcAisXUREjga5umXAxmz1rFh25GMzw5sZUAACAAQAAgAAAAIAAAAAAAAAAAAAAAA==';
        Psbt psbt = Psbt.parse(genPsbt);
        // expect(psbt.derivationPathList[0].path, "m/84'/1'/0'");
        expect(psbt.unsignedTransaction!.transactionHash,
            'b968c83476792ac3ead52749f61957ce926dca5d9749fa6eed5440ebe3e44290');
        expect(psbt.inputs[0].witnessUtxo?.amount.toString(), '11524');
      });

      test('Generate psbt from base64 3', () {
        String psbtString =
            'cHNidP8BANgBAAAAAiA1xcd/piDGOrEAk0EkJ1R+w+u3t6kUa1I0Gt3cB94UDAAAAAD9////+uZSyCfH79Q3JxE8H0ISJfFzHw7Lg/hdJeJqKOS514QAAAAAAP3///8ETAQAAAAAAAAWABS1RUJBOFW8oIlOhVt4WM0HvKh7gBQFAAAAAAAAFgAU8UwR/kro9gqHyc7Ff4JC+m6UksmwBAAAAAAAABYAFMSNq3RDJdWnCCNQdacqD0+mxRZvsNsAAAAAAAAWABTxTBH+Suj2CofJzsV/gkL6bpSSybVxJwAAAQD9PQgCAAAAAAEBl1faOpIUOOE39O7nc7wFaoI4EDvr6YWEZrSjR3nk0kYBAAAAAP3///870AcAAAAAAAAiUSB41ZeH6VY4dmYbYjG7WKOXClvXIovKRehsufx5fZB3Gk4bAAAAAAAAFgAUmuFp100YfbVWMgPYWUymepQJaQhOGwAAAAAAABYAFNTc2WOcwZEos3+jLD6dqXRnTK2dThsAAAAAAAAWABQsv3IFyzgo+UZzfU37WXRY7uf1d7gLAAAAAAAAFgAUp0xNEcGFE6y1shIJGPRq7BxIyIy4CwAAAAAAABYAFC8DGsxscZQ/pzBxEkbwNFeTtFM8irMkAAAAAAAiUSD67BwiZWl/Po4xIiGHEhzN1eRIX6wZE9filhqzrrte2E4bAAAAAAAAFgAUHNvVRO9avbmCXJgVVwMV1g0i0xboAwAAAAAAACJRIF43kymSsN0WG7dJPCyj/J64FcxVhS5pL5zrVMXmpS4DuAsAAAAAAAAWABSoSqJYvf0kKvt/FOjIAwH1+zAAU9AHAAAAAAAAIlEgQPULNXNOr097hvuBeDn3Lw6S4eXgilSkyAdnnV8ASznQBwAAAAAAACJRIFDWVp4cSnlRruveiA3kkgEyv9qAc9PQC2RH1eJHS/pK6AMAAAAAAAAWABS1RUJBOFW8oIlOhVt4WM0HvKh7gE4bAAAAAAAAFgAUVx2qRlEpZ596y7+gf0gQl4D7Ux3gLgAAAAAAABYAFOgAaz2XcG/ERcsvrNKfHarIMKyElg8AAAAAAAAWABQscbNNf4epNqAWLcMp9F1yACJ8qaAPAAAAAAAAIlEgBSsAiEmG2fNtu3MkVqiseMjJt5lQs6RCitpTi33vSONOGwAAAAAAABYAFPK6oluBIv4seo/AsvSaJ/oMNDsMcBcAAAAAAAAWABTpSn6EJzKNZc3IoF0Ifw1i/02/jugDAAAAAAAAFgAU8Nu7doN2IMRyFe2oAywt6k3Sejq4CwAAAAAAABYAFPnZdFMnYOhpJ/5nbYPK3dv4ajwIuAsAAAAAAAAWABRjLpAhPq0BYYrJ1vjWP8jfcaj+SrgLAAAAAAAAFgAULKf4gsgPttO80N/dvVDLa9uyc8W4CwAAAAAAABYAFLOawkSKkzmCwOYPxmWZGciBpt0IThsAAAAAAAAWABS9MSBXSC41DwcBB2LWYVJbHdkW+7gLAAAAAAAAFgAUmp4nMiXmaCFTYxDdWLBtERj84ru4CwAAAAAAABYAFJmEuC9aP5AHizXs+ESoWQQ3TD2LuAsAAAAAAAAWABSe1ZRfXz/BpA9pEd8Ig8GWa57LfrgLAAAAAAAAFgAUThXcLKxLByVaJIH+CD6Mtx2EuAO4CwAAAAAAABYAFIphWqa7KNfP9yQFGv5UE/XXFiXbuAsAAAAAAAAWABT4taAOIkhQ/p2x7/c8RB1PBFVJbdAHAAAAAAAAFgAUDNJn8nX2FDN9lRaNNI6eItDf6cXoAwAAAAAAACJRIPxIqkOLqd90nyUZb9gOl9MMRxSQNfS0PHesX5TPfPr3cBcAAAAAAAAiUSAeyArV0BXs9YzrFHUypGQQ85vwhA+ni4+W7y+xtQntDdAHAAAAAAAAIlEgEfM800bsFJzTmZYwpN37cXlw63vmB/s1di9K5AyF3GlwFwAAAAAAABYAFGEtSxhvR3rGOOYnAnYuPeJ6kNEduAsAAAAAAAAWABQY05CynqPwd0xiLEnddHtuOmd2crgLAAAAAAAAFgAUp0Lc/989r5oJuROrAaEXPCerdYO4CwAAAAAAABYAFODWIy/YPzMN/aydkyUoWIW8bbrmThsAAAAAAAAWABTv0S2FWp3/Qyi3txq7jlGLGI7tRbgLAAAAAAAAFgAUagidCO+nR4OkjrsSAxBh4DGFnvy4CwAAAAAAABYAFFK+NdKv5UjVOJAuicj2YPjodw81cBcAAAAAAAAWABQAbyMRF1N7YZ1qLqSvUPq7CxJxUbgLAAAAAAAAFgAUNbDKz2yHOuRPcZ9UF7gIPStbJC3oAwAAAAAAABYAFFYhdmS2wtgLXzqAzt/bFRDS3/OQpjYAAAAAAAAWABQtMGeoWqOpHgQUl5v4u35sXNej5ugDAAAAAAAAFgAUk1vkka8Ch7uxMJIzhCNS4xATFBzQBwAAAAAAABYAFGjGNREV3Ro27dvwhRFTrxYBT082ThsAAAAAAAAWABRKO+3WSpkoNIQJgYt8TLvwleM65U4bAAAAAAAAFgAUqEL8a9E+DN8g2CsNioVQGESDVhi4CwAAAAAAABYAFDwpNbIjOC+LuKVIaU0lKd7PZ7tOuAsAAAAAAAAWABTotF8awwjhYZv6ld/lrePUO/arNLgLAAAAAAAAFgAUIVlbsicjUYc+GK6QIRPkl637e/TQBwAAAAAAACJRIJOlx+r0brWX9LgNPOC3kx03qSXMF5Na3ZFIEm7jrYF8ThsAAAAAAAAWABQJIUoPTt7geI5eIiAHOyJ13SuIyegDAAAAAAAAFgAUobLK/Fpn/TV3zsB5oj7y+FzUZTy4CwAAAAAAABYAFKlPJbTMjemGOn47Ye9xUpNvCIWsuAsAAAAAAAAWABRwNWEOW/9mvhemA6KRb1lUA8o9x7gLAAAAAAAAFgAUynOwBbBmtNLGH1qcp0JpF8XXB9cCRzBEAiB9vbguiayyJ2DMSMMapPV2oezh0L0kQFTCyVvW5+0N1wIgUh515mEWKNpoStth7zoRBqC1LZ+WLQhMBtuKY8nHANgBIQIKrChpW3DO5pwI1bjLVDX1SjSlYmWKx5zXpcdavMBIhdJoJwABAR/oAwAAAAAAABYAFLVFQkE4VbygiU6FW3hYzQe8qHuAIgYCRsGOp8ViS4fl9lpghCyaIrJ65+NjCpWr6zVFUll2GCQYmMfXdFQAAIABAACAAAAAgAAAAAAAAAAAAAEAvwIAAAAAAQFsGVY6XEFc+5KCE4jmpSnc4upA1Y6xDQf7w0qUNTqYdwAAAAAAAQAAAAHn5gAAAAAAABYAFMSNq3RDJdWnCCNQdacqD0+mxRZvAkcwRAIgadmTL9bf5NBYCZeOlQh1ZzCRe7EGs0YxQcxbUaK7cG8CIAycPHoyRY0OowG+Mp3xqd0M9j9yMkc/N/Nv3w7871tZASECRsGOp8ViS4fl9lpghCyaIrJ65+NjCpWr6zVFUll2GCQAAAAAAQEf5+YAAAAAAAAWABTEjat0QyXVpwgjUHWnKg9PpsUWbyIGAreJ4sB7Ik8fypffuBdhxBul3jHqGlUp/EcuZxLh7xVOGJjH13RUAACAAQAAgAAAAIAAAAAAAQAAAAAiAgJGwY6nxWJLh+X2WmCELJoisnrn42MKlavrNUVSWXYYJBiYx9d0VAAAgAEAAIAAAACAAAAAAAAAAAAAIgIC+q8/Jxb2rsWiT7FGlYyPL8OWpjSk718idglFUcSdpUAYmMfXdFQAAIABAACAAAAAgAAAAAACAAAAACICAreJ4sB7Ik8fypffuBdhxBul3jHqGlUp/EcuZxLh7xVOGJjH13RUAACAAQAAgAAAAIAAAAAAAQAAAAAiAgL6rz8nFvauxaJPsUaVjI8vw5amNKTvXyJ2CUVRxJ2lQBiYx9d0VAAAgAEAAIAAAACAAAAAAAIAAAAA';
        Psbt psbt = Psbt.parse(psbtString);
        expect(psbt.serialize().replaceAll("AA==", ""), psbtString);
      });

      test('Generate psbt from base64 4', () {
        String psbtString =
            'cHNidP8BAKACAAAAAqsJSaCMWvfEm4IS9Bfi8Vqz9cM9zxU4IagTn4d6W3vkAAAAAAD+////qwlJoIxa98SbghL0F+LxWrP1wz3PFTghqBOfh3pbe+QBAAAAAP7///8CYDvqCwAAAAAZdqkUdopAu9dAy+gdmI5x3ipNXHE5ax2IrI4kAAAAAAAAGXapFG9GILVT+glechue4O/p+gOcykWXiKwAAAAAAAEHakcwRAIgR1lmF5fAGwNrJZKJSGhiGDR9iYZLcZ4ff89X0eURZYcCIFMJ6r9Wqk2Ikf/REf3xM286KdqGbX+EhtdVRs7tr5MZASEDXNxh/HupccC1AaZGoqg7ECy0OIEhfKaC3Ibi1z+ogpIAAQEgAOH1BQAAAAAXqRQ1RebjO4MsRwUPJNPuuTycA5SLx4cBBBYAFIXRNTfy4mVAWjTbr6nj3aAfuCMIAAAA';
        Psbt psbt = Psbt.parse(psbtString);
        expect(psbt.serialize().replaceAll("AA==", ""), psbtString);
      });

      test('Generate psbt from base64 5', () {
        String psbtString =
            'cHNidP8BANgBAAAAAiA1xcd/piDGOrEAk0EkJ1R+w+u3t6kUa1I0Gt3cB94UDAAAAAD9////+uZSyCfH79Q3JxE8H0ISJfFzHw7Lg/hdJeJqKOS514QAAAAAAP3///8ETAQAAAAAAAAWABS1RUJBOFW8oIlOhVt4WM0HvKh7gBQFAAAAAAAAFgAU8UwR/kro9gqHyc7Ff4JC+m6UksmwBAAAAAAAABYAFMSNq3RDJdWnCCNQdacqD0+mxRZvsNsAAAAAAAAWABTxTBH+Suj2CofJzsV/gkL6bpSSybVxJwAAAQD9PQgCAAAAAAEBl1faOpIUOOE39O7nc7wFaoI4EDvr6YWEZrSjR3nk0kYBAAAAAP3///870AcAAAAAAAAiUSB41ZeH6VY4dmYbYjG7WKOXClvXIovKRehsufx5fZB3Gk4bAAAAAAAAFgAUmuFp100YfbVWMgPYWUymepQJaQhOGwAAAAAAABYAFNTc2WOcwZEos3+jLD6dqXRnTK2dThsAAAAAAAAWABQsv3IFyzgo+UZzfU37WXRY7uf1d7gLAAAAAAAAFgAUp0xNEcGFE6y1shIJGPRq7BxIyIy4CwAAAAAAABYAFC8DGsxscZQ/pzBxEkbwNFeTtFM8irMkAAAAAAAiUSD67BwiZWl/Po4xIiGHEhzN1eRIX6wZE9filhqzrrte2E4bAAAAAAAAFgAUHNvVRO9avbmCXJgVVwMV1g0i0xboAwAAAAAAACJRIF43kymSsN0WG7dJPCyj/J64FcxVhS5pL5zrVMXmpS4DuAsAAAAAAAAWABSoSqJYvf0kKvt/FOjIAwH1+zAAU9AHAAAAAAAAIlEgQPULNXNOr097hvuBeDn3Lw6S4eXgilSkyAdnnV8ASznQBwAAAAAAACJRIFDWVp4cSnlRruveiA3kkgEyv9qAc9PQC2RH1eJHS/pK6AMAAAAAAAAWABS1RUJBOFW8oIlOhVt4WM0HvKh7gE4bAAAAAAAAFgAUVx2qRlEpZ596y7+gf0gQl4D7Ux3gLgAAAAAAABYAFOgAaz2XcG/ERcsvrNKfHarIMKyElg8AAAAAAAAWABQscbNNf4epNqAWLcMp9F1yACJ8qaAPAAAAAAAAIlEgBSsAiEmG2fNtu3MkVqiseMjJt5lQs6RCitpTi33vSONOGwAAAAAAABYAFPK6oluBIv4seo/AsvSaJ/oMNDsMcBcAAAAAAAAWABTpSn6EJzKNZc3IoF0Ifw1i/02/jugDAAAAAAAAFgAU8Nu7doN2IMRyFe2oAywt6k3Sejq4CwAAAAAAABYAFPnZdFMnYOhpJ/5nbYPK3dv4ajwIuAsAAAAAAAAWABRjLpAhPq0BYYrJ1vjWP8jfcaj+SrgLAAAAAAAAFgAULKf4gsgPttO80N/dvVDLa9uyc8W4CwAAAAAAABYAFLOawkSKkzmCwOYPxmWZGciBpt0IThsAAAAAAAAWABS9MSBXSC41DwcBB2LWYVJbHdkW+7gLAAAAAAAAFgAUmp4nMiXmaCFTYxDdWLBtERj84ru4CwAAAAAAABYAFJmEuC9aP5AHizXs+ESoWQQ3TD2LuAsAAAAAAAAWABSe1ZRfXz/BpA9pEd8Ig8GWa57LfrgLAAAAAAAAFgAUThXcLKxLByVaJIH+CD6Mtx2EuAO4CwAAAAAAABYAFIphWqa7KNfP9yQFGv5UE/XXFiXbuAsAAAAAAAAWABT4taAOIkhQ/p2x7/c8RB1PBFVJbdAHAAAAAAAAFgAUDNJn8nX2FDN9lRaNNI6eItDf6cXoAwAAAAAAACJRIPxIqkOLqd90nyUZb9gOl9MMRxSQNfS0PHesX5TPfPr3cBcAAAAAAAAiUSAeyArV0BXs9YzrFHUypGQQ85vwhA+ni4+W7y+xtQntDdAHAAAAAAAAIlEgEfM800bsFJzTmZYwpN37cXlw63vmB/s1di9K5AyF3GlwFwAAAAAAABYAFGEtSxhvR3rGOOYnAnYuPeJ6kNEduAsAAAAAAAAWABQY05CynqPwd0xiLEnddHtuOmd2crgLAAAAAAAAFgAUp0Lc/989r5oJuROrAaEXPCerdYO4CwAAAAAAABYAFODWIy/YPzMN/aydkyUoWIW8bbrmThsAAAAAAAAWABTv0S2FWp3/Qyi3txq7jlGLGI7tRbgLAAAAAAAAFgAUagidCO+nR4OkjrsSAxBh4DGFnvy4CwAAAAAAABYAFFK+NdKv5UjVOJAuicj2YPjodw81cBcAAAAAAAAWABQAbyMRF1N7YZ1qLqSvUPq7CxJxUbgLAAAAAAAAFgAUNbDKz2yHOuRPcZ9UF7gIPStbJC3oAwAAAAAAABYAFFYhdmS2wtgLXzqAzt/bFRDS3/OQpjYAAAAAAAAWABQtMGeoWqOpHgQUl5v4u35sXNej5ugDAAAAAAAAFgAUk1vkka8Ch7uxMJIzhCNS4xATFBzQBwAAAAAAABYAFGjGNREV3Ro27dvwhRFTrxYBT082ThsAAAAAAAAWABRKO+3WSpkoNIQJgYt8TLvwleM65U4bAAAAAAAAFgAUqEL8a9E+DN8g2CsNioVQGESDVhi4CwAAAAAAABYAFDwpNbIjOC+LuKVIaU0lKd7PZ7tOuAsAAAAAAAAWABTotF8awwjhYZv6ld/lrePUO/arNLgLAAAAAAAAFgAUIVlbsicjUYc+GK6QIRPkl637e/TQBwAAAAAAACJRIJOlx+r0brWX9LgNPOC3kx03qSXMF5Na3ZFIEm7jrYF8ThsAAAAAAAAWABQJIUoPTt7geI5eIiAHOyJ13SuIyegDAAAAAAAAFgAUobLK/Fpn/TV3zsB5oj7y+FzUZTy4CwAAAAAAABYAFKlPJbTMjemGOn47Ye9xUpNvCIWsuAsAAAAAAAAWABRwNWEOW/9mvhemA6KRb1lUA8o9x7gLAAAAAAAAFgAUynOwBbBmtNLGH1qcp0JpF8XXB9cCRzBEAiB9vbguiayyJ2DMSMMapPV2oezh0L0kQFTCyVvW5+0N1wIgUh515mEWKNpoStth7zoRBqC1LZ+WLQhMBtuKY8nHANgBIQIKrChpW3DO5pwI1bjLVDX1SjSlYmWKx5zXpcdavMBIhdJoJwABAR/oAwAAAAAAABYAFLVFQkE4VbygiU6FW3hYzQe8qHuAIgYCRsGOp8ViS4fl9lpghCyaIrJ65+NjCpWr6zVFUll2GCQYmMfXdFQAAIABAACAAAAAgAAAAAAAAAAAAAEAvwIAAAAAAQFsGVY6XEFc+5KCE4jmpSnc4upA1Y6xDQf7w0qUNTqYdwAAAAAAAQAAAAHn5gAAAAAAABYAFMSNq3RDJdWnCCNQdacqD0+mxRZvAkcwRAIgadmTL9bf5NBYCZeOlQh1ZzCRe7EGs0YxQcxbUaK7cG8CIAycPHoyRY0OowG+Mp3xqd0M9j9yMkc/N/Nv3w7871tZASECRsGOp8ViS4fl9lpghCyaIrJ65+NjCpWr6zVFUll2GCQAAAAAAQEf5+YAAAAAAAAWABTEjat0QyXVpwgjUHWnKg9PpsUWbyIGAreJ4sB7Ik8fypffuBdhxBul3jHqGlUp/EcuZxLh7xVOGJjH13RUAACAAQAAgAAAAIAAAAAAAQAAAAAiAgJGwY6nxWJLh+X2WmCELJoisnrn42MKlavrNUVSWXYYJBiYx9d0VAAAgAEAAIAAAACAAAAAAAAAAAAAIgIC+q8/Jxb2rsWiT7FGlYyPL8OWpjSk718idglFUcSdpUAYmMfXdFQAAIABAACAAAAAgAAAAAACAAAAACICAreJ4sB7Ik8fypffuBdhxBul3jHqGlUp/EcuZxLh7xVOGJjH13RUAACAAQAAgAAAAIAAAAAAAQAAAAAiAgL6rz8nFvauxaJPsUaVjI8vw5amNKTvXyJ2CUVRxJ2lQBiYx9d0VAAAgAEAAIAAAACAAAAAAAIAAAAA';
        Psbt psbt = Psbt.parse(psbtString);
        expect(psbt.unsignedTransaction!.transactionHash,
            "71ae48a404ce3ad731981532b3dbbde539f27ffc042c0f830576b50478cc16ea");
        expect(psbt.outputs[0].bip32Derivations.single.publicKey,
            "0246c18ea7c5624b87e5f65a60842c9a22b27ae7e3630a95abeb35455259761824");
      });
      test('Generate psbt from base64 6', () {
        String psbtString =
            'cHNidP8BAIkCAAAAAfNQVSxA8DG4n4i3H1s1j2RJpIkpZ3X5bZoBEPlWLTo5AAAAAAD/////Apg6AAAAAAAAIgAgJRhRa9P3QWARqg+7N8PqjjBht5hkC0zTebkRkzx3NeqtSQEAAAAAACIAIP9vANiW3Z4tVtCAsOsqO62JSFbOgRbyRCv++o/yEPZRAAAAAE8BAldUgwQ591iwgAAAAorbsW1x14HiywcBbOJN5QGKT7zr//rK5XGdiTaeopVFA1w0v9PEyzuK+SuMrYm59D0AC1yhH4Q2Mz2kFBuolXvfFJYUnjQwAACAAQAAgAAAAIACAACATwECV1SDBHIub6uAAAAChfZG32EzkK5e6q/8nJq2Q7j/4YTVHvILSa2OfRCAhbcCqEd4vSwUNu7sajcyrNDWG6bn4HpZAOwF1GUqAWjy3ogUNgkjyTAAAIABAACAAAAAgAIAAIBPAQJXVIMEpLtogYAAAAKqj/e/lMHOWC7quWCPi8I+tUguT3HLE0WdYAYXJWj2cwMiRP7BirY0IFk3TaIrbc7bFb342BEK3RLjNKcXVFm2rhSbyeZbMAAAgAEAAIAAAACAAgAAgAABASughgEAAAAAACIAIGqUPLeTUPZ9rqI0uitCmxnaYzZTtT17oSpLlIvvo5duIgYC1kgcHp6tP4ZQjsXUtRUImuQFBfZCkB4HiCQYTpENM2MYlhSeNFQAAIABAACAAAAAgAAAAAAAAAAAIgYChpECvtMyJwff6+rwb54PibXRM+SO5IG81iTfwfobGIAYNgkjyVQAAIABAACAAAAAgAAAAAAAAAAAIgYCgQbltUSeC3jn4GxkNfckuXl9sJJu07pZsB1uPe6P10sYm8nmW1QAAIABAACAAAAAgAAAAAAAAAAAAQVpUiECgQbltUSeC3jn4GxkNfckuXl9sJJu07pZsB1uPe6P10shAoaRAr7TMicH3+vq8G+eD4m10TPkjuSBvNYk38H6GxiAIQLWSBwenq0/hlCOxdS1FQia5AUF9kKQHgeIJBhOkQ0zY1OuAAEDBJg6AAABBCMiACAlGFFr0/dBYBGqD7s3w+qOMGG3mGQLTNN5uRGTPHc16gABAwStSQEAAQQjIgAg/28A2Jbdni1W0ICw6yo7rYlIVs6BFvJEK/76j/IQ9lEiAgOh36B2evQihVn9BDRQgjZT1y9wJWpBNT+OhvfvWvhIcxyWFJ40MAAAgAEAAIAAAACAAgAAgAEAAAABAAAAIgIDs94XcehAh+/pkSmEfdnxKPW0L6Ve4kjh48jGlJk3uzgcNgkjyTAAAIABAACAAAAAgAIAAIABAAAAAQAAACICAuNIkH306xQBwBgDsP1AsAMxrwSNnpKwO2WjH4tzlPqtHJvJ5lswAACAAQAAgAAAAIACAACAAQAAAAEAAAAAAA==';
        Psbt psbt = Psbt.parse(psbtString);
        expect(psbt.extendedPublicKeyList.length, 3);
      });

      test('Generate psbt from base64 7', () {
        String psbtString =
            'cHNidP8BAFICAAAAAWUg7t4pxeA0A2pGGYAUkmjiY/7YpbjlJ+rYhiEj45BrAQAAAAABAAAAAfgqAAAAAAAAFgAUc/eqTbaEfqsnxZIU9u1yVGJ+feAAAAAAIgEChVOU1Zf1Ia2blwWLDAjxZrf+CE3VFyfmwWr8eJgiWM4Qd0e+VFQAAIABAACAAAAAgAABAN4CAAAAAAEBs4jOPTSThTEdjG6QIX4gambTCssZE2kUV3nCcApKPYUAAAAAAP3///8CI+cUEgAAAAAWABTJ0Ri4AKGR8zDoBd3jeQa9j3A6jwQtAAAAAAAAFgAUyzJcKawdn5xWq3fH9ln2owSnvQICRzBEAiBsMs59znYIj9uBw2u6EQrkrdOOzr/3rgPDYwgpOg35eQIgP3jemekJGVvwqBSWUK7VM+urYcmL5NatuIZGPdVQ4/8BIQLHhxEGkXj/F9d75Tp6ztu6ysTayik+QsYfcwM2IQj9ImUFKwABAR8ELQAAAAAAABYAFMsyXCmsHZ+cVqt3x/ZZ9qMEp70CIgYDOwSSv1wKAiKlXN6gTNwCKxdRESOBrm6ZcDGbPWsWHbkYzPDmxlQAAIABAACAAAAAgAAAAAAAAAAAIgIDOwSSv1wKAiKlXN6gTNwCKxdRESOBrm6ZcDGbPWsWHblIMEUCIQDzaaPhvftio/+HX6YLyYNDJt6teJok/8svr19IYoJA6AIgFMwhYwmo3tKWWXz9JoBShynApV5Dgm2K99Fg1Fvj34YBAAEDBPgqAAABBBcWABRz96pNtoR+qyfFkhT27XJUYn594CICApaPYnyq0NL/g79f7tMP2059h/m9ZVfoDSuJjgdjz4f6GMzw5sZUAACAAQAAgAAAAIAAAAAAAQAAAAAA';
        Psbt psbt = Psbt.parse(psbtString);
        expect(psbt.inputs[0].partialSig![0].signature,
            '3045022100f369a3e1bdfb62a3ff875fa60bc9834326dead789a24ffcb2faf5f48628240e8022014cc216309a8ded296597cfd2680528729c0a55e43826d8af7d160d45be3df8601');
        expect(psbt.inputs[0].partialSig![0].publicKey,
            '033b0492bf5c0a0222a55cdea04cdc022b1751112381ae6e9970319b3d6b161db9');
      });
    });

    group('Psbt.fromMap', () {
      test('Generate psbt from key map', () {
        Map<String, dynamic> keyMap = signedPsbt.toKeyMap();
        Psbt psbt = Psbt.fromMap(keyMap);
        expect(psbt.serialize(), signedPsbt.serialize());
      });
    });
    group('addPartialSig', () {
      test('Add signature to psbt', () {
        unsignedPsbt.inputs[0].addPartialSig(
            '3045022100de494cd0a05a5621d8303a024130fc43550af2ec456de026174c542dfb1706e5022037f358ddba9025abc70d19693014304158eda80877e00f4b9cea86d18d4fad9801',
            '0246c18ea7c5624b87e5f65a60842c9a22b27ae7e3630a95abeb35455259761824');

        expect(signedPsbt.serialize(), unsignedPsbt.serialize());
        unsignedPsbt = PsbtFixture.p2wshUnsigned();
      });
    });
    group('getKeyType', () {
      test('Get key type for psbt (input)', () {
        expect(Psbt.getKeyType(Psbt.inputKeyType, 'WITNESS_UTXO'), '01');
      });
      test('Get key type for psbt (global)', () {
        expect(Psbt.getKeyType(Psbt.globalKeyType, 'XPUB'), '01');
      });
      test('Get key type for psbt (output)', () {
        expect(Psbt.getKeyType(Psbt.outputKeyType, 'AMOUNT'), '03');
      });
    });
    group('getAggregatedPublicNonce', () {
      test('Get aggregated public nonce from input index', () {
        TaprootVault vault = WalletFixture.p2trMultikeyVault();
        KeyStore keyStore = vault.keyStoreList[0];
        Psbt psbt = Psbt.fromTransaction(
            Transaction.forSinglePayment(
                [UtxoFixture.common(AddressType.p2tr)],
                vault.getAddress(1),
                '${vault.derivationPath}/1/1',
                15000,
                3,
                vault),
            vault);
        Psbt noncePsbt =
            Psbt.parse(keyStore.addPublicNonceToPsbt(psbt.serialize()));
        expect(noncePsbt.getAggregatedPublicNonce(0),
            noncePsbt.inputs[0].getAggregatedPublicNonce());
      });
    });
    group('getSignedTransaction', () {
      test('Get signed transaction from psbt', () {
        final String signedTxHex =
            signedPsbt.getSignedTransaction(AddressType.p2wpkh).serialize();
        expect(Transaction.parse(signedTxHex).serialize(), signedTxHex);
      });

      test('rejects duplicated signatures when finalizing p2wsh', () {
        final Psbt psbt = PsbtFixture.p2wshSigned();
        final Signature firstSignature = psbt.inputs[0].partialSig!.first;
        final String secondPublicKey = psbt.inputs[0].partialSig![1].publicKey;
        psbt.inputs[0].partialSig![1] =
            Signature(firstSignature.signature, secondPublicKey);

        expect(() => psbt.getSignedTransaction(AddressType.p2wsh),
            throwsA(isA<PsbtException>()));
      });

      test('Taproot defaults to SIGHASH_DEFAULT without a PSBT sighash field',
          () {
        final Psbt psbt = PsbtFixture.p2trKeyPathUnsigned();
        final Map<String, dynamic> inputMap = psbt.toKeyMap()['inputs'][0];

        expect(inputMap.containsKey('03'), isFalse);
        expect(Psbt.parse(psbt.serialize()).inputs[0].sighashType, isNull);
      });

      test('Taproot SIGHASH_ALL is parsed, signed and finalized consistently',
          () {
        final TaprootVault vault = WalletFixture.p2trKeyPathVault();
        final Psbt unsigned = PsbtFixture.p2trKeyPathUnsigned();
        unsigned.toKeyMap()['inputs'][0]['03'] = '01000000';
        final Psbt withSighashAll = Psbt.fromMap(unsigned.toKeyMap());

        final Psbt signed =
            Psbt.parse(vault.addSignatureToPsbt(withSighashAll.serialize()));
        expect(signed.inputs[0].sighashType, 0x01);
        expect(signed.inputs[0].tapKeySig, hasLength(130));
        expect(signed.inputs[0].tapKeySig, endsWith('01'));

        final Transaction transaction =
            signed.getSignedTransaction(AddressType.p2tr);
        expect(transaction.inputs[0].witnessList.single, endsWith('01'));
      });

      test('rejects unsupported Taproot sighash types before signing', () {
        final TaprootVault vault = WalletFixture.p2trKeyPathVault();
        final Psbt unsigned = PsbtFixture.p2trKeyPathUnsigned();
        unsigned.toKeyMap()['inputs'][0]['03'] = '02000000';
        final Psbt unsupported = Psbt.fromMap(unsigned.toKeyMap());

        expect(() => vault.addSignatureToPsbt(unsupported.serialize()),
            throwsUnsupportedError);
      });

      Psbt signedProposal({WalletBase? foreignSigner}) =>
          Psbt.parse(vault.addSignatureToPsbt(
              PayjoinFixture.senderProposal(foreignSigner: foreignSigner)
                  .serialize(),
              allowFinalizedForeignInputs: true));

      void expectValidExtraction(Psbt psbt, AddressType addressType) {
        final Transaction tx =
            psbt.getSignedTransaction(addressType, allowFinalizedInputs: true);
        expect(
            tx.validateSpend(
                psbt.inputs.map((input) => input.witnessUtxo!).toList()),
            isTrue);
        for (int i = 0; i < psbt.inputs.length; i++) {
          if (psbt.inputs[i].isFinalized) {
            expect(tx.inputs[i].witnessList, psbt.inputs[i].finalScriptWitness);
          }
        }
      }

      test('payjoin: rejects a finalized input by default', () {
        Matcher rejectedAt(int inputIndex) => throwsA(isA<PsbtException>()
            .having((e) => e.code, 'code', PsbtErrorCode.insufficientSignatures)
            .having((e) => e.inputIndex, 'inputIndex', inputIndex));

        final Psbt p2wpkh = Psbt.parse(vault.addSignatureToPsbt(
            PayjoinFixture.senderProposal().serialize(),
            allowFinalizedForeignInputs: true));
        expect(() => p2wpkh.getSignedTransaction(AddressType.p2wpkh),
            rejectedAt(1));
        expect(
            () => p2wpkh
                .finalizeInputs()
                .getSignedTransaction(AddressType.p2wpkh),
            rejectedAt(0));

        final MultisignatureVault multisig = WalletFixture.p2wshVault();
        final Psbt p2wsh = Psbt.parse(multisig.addSignatureToPsbt(
            _payjoinMultisigProposal(multisig).serialize(),
            allowFinalizedForeignInputs: true));
        expect(
            () => p2wsh.getSignedTransaction(AddressType.p2wsh), rejectedAt(0));

        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        final Psbt p2tr = Psbt.parse(taproot.addSignatureToPsbt(
            _payjoinTaprootProposal(taproot).serialize(),
            allowFinalizedForeignInputs: true));
        expect(
            () => p2tr.getSignedTransaction(AddressType.p2tr), rejectedAt(1));
      });

      test('payjoin: extracts our inputs beside a foreign P2WPKH input', () {
        expectValidExtraction(signedProposal(), AddressType.p2wpkh);
        expectValidExtraction(
            signedProposal().finalizeInputs(), AddressType.p2wpkh);
      });

      test(
          'payjoin: extracts our inputs beside a foreign Taproot key-path input',
          () {
        final Psbt psbt = signedProposal(
            foreignSigner: PayjoinFixture.taprootCounterpartyVault());

        expectValidExtraction(psbt, AddressType.p2wpkh);
        expectValidExtraction(psbt.finalizeInputs(), AddressType.p2wpkh);
      });

      test('payjoin: rejects an invalid foreign Taproot witness', () {
        final Psbt psbt = signedProposal(
            foreignSigner: PayjoinFixture.taprootCounterpartyVault());
        final String signature = psbt.inputs[1].finalScriptWitness!.single;
        // Change the last byte of the Schnorr signature.
        final String forged = signature.substring(0, signature.length - 2) +
            (signature.endsWith('00') ? '01' : '00');
        psbt.toKeyMap()['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness([forged]);

        expect(
            () => Psbt.fromMap(psbt.toKeyMap()).getSignedTransaction(
                AddressType.p2wpkh,
                allowFinalizedInputs: true),
            throwsA(isA<PsbtException>()
                .having((e) => e.code, 'code', PsbtErrorCode.invalidSignature)
                .having((e) => e.inputIndex, 'inputIndex', 1)));
      });

      test(
          'payjoin: copies a foreign single-key P2WSH witness it cannot verify',
          () {
        final Psbt psbt = signedProposal();
        final Map<String, dynamic> keyMap = psbt.toKeyMap();
        final String pubkey = '02${'11' * 32}';
        final String witnessScript = '21${pubkey}ac';
        final String signature = '30${'22' * 70}01';
        final TransactionOutput p2wshUtxo = TransactionOutput.parse(
            '${Codec.encodeHex(Converter.intToLittleEndianBytes(100000, 8))}'
            '220020${Hash.sha256fromHex(witnessScript)}');
        keyMap['inputs'][1]['01'] = p2wshUtxo.serialize();
        keyMap['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness([signature, witnessScript]);

        final Transaction tx = Psbt.parse(Psbt.fromMap(keyMap).serialize())
            .getSignedTransaction(AddressType.p2wpkh,
                allowFinalizedInputs: true);

        expect(tx.inputs[1].witnessList, [signature, witnessScript]);
      });

      test('payjoin: still rejects an invalid foreign P2WPKH witness', () {
        final Psbt psbt = signedProposal();
        final List<String> witness = psbt.inputs[1].finalScriptWitness!;
        final String signature = witness.first;
        // Change a byte inside r, keeping the DER encoding.
        final String forged = signature.replaceRange(
            20, 22, signature.substring(20, 22) == '00' ? '01' : '00');
        psbt.toKeyMap()['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness([forged, witness.last]);

        expect(
            () => Psbt.fromMap(psbt.toKeyMap()).getSignedTransaction(
                AddressType.p2wpkh,
                allowFinalizedInputs: true),
            throwsA(isA<PsbtException>()
                .having((e) => e.code, 'code', PsbtErrorCode.invalidSignature)
                .having((e) => e.inputIndex, 'inputIndex', 1)));
      });

      test(
          'payjoin: copies a foreign P2WPKH witness signed with another sighash',
          () {
        final Psbt psbt = signedProposal();
        final Map<String, dynamic> keyMap = psbt.toKeyMap();
        final List<String> witness = psbt.inputs[1].finalScriptWitness!;
        // Not valid for the SIGHASH_ALL digest, the only one checked here.
        final String forged = witness.first.replaceRange(
            20, 22, witness.first.substring(20, 22) == '00' ? '01' : '00');
        final String signature = '${forged.substring(0, forged.length - 2)}83';
        keyMap['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness([signature, witness.last]);

        final Transaction tx = Psbt.parse(Psbt.fromMap(keyMap).serialize())
            .getSignedTransaction(AddressType.p2wpkh,
                allowFinalizedInputs: true);

        expect(tx.inputs[1].witnessList, [signature, witness.last]);
      });

      test(
          'payjoin: copies a foreign multisig P2WSH witness signed with another sighash',
          () {
        final Psbt psbt = signedProposal();
        final Map<String, dynamic> keyMap = psbt.toKeyMap();
        final String witnessScript = '5121${'02${'11' * 32}'}51ae';
        final String signature = '30${'22' * 70}83';
        keyMap['inputs'][1]['01'] = TransactionOutput.parse(
                '${Codec.encodeHex(Converter.intToLittleEndianBytes(100000, 8))}'
                '220020${Hash.sha256fromHex(witnessScript)}')
            .serialize();
        keyMap['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness(['', signature, witnessScript]);

        final Psbt proposal = Psbt.parse(Psbt.fromMap(keyMap).serialize());

        final Transaction tx = proposal.getSignedTransaction(AddressType.p2wpkh,
            allowFinalizedInputs: true);

        expect(tx.inputs[1].witnessList, proposal.inputs[1].finalScriptWitness);
        expect(tx.inputs[1].witnessList.skip(1), [signature, witnessScript]);
      });

      test('payjoin: copies a foreign Taproot signature with another sighash',
          () {
        final Psbt psbt = signedProposal(
            foreignSigner: PayjoinFixture.taprootCounterpartyVault());
        final Map<String, dynamic> keyMap = psbt.toKeyMap();
        final String signature =
            '${psbt.inputs[1].finalScriptWitness!.single.substring(0, 128)}83';
        keyMap['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness([signature]);

        final Transaction tx = Psbt.parse(Psbt.fromMap(keyMap).serialize())
            .getSignedTransaction(AddressType.p2wpkh,
                allowFinalizedInputs: true);

        expect(tx.inputs[1].witnessList, [signature]);
      });

      test('payjoin: writes a foreign final scriptSig', () {
        final Psbt psbt = signedProposal();
        final Map<String, dynamic> keyMap = psbt.toKeyMap();
        final String redeemScript = '0014${'ab' * 20}';
        final String p2shScript =
            'a914${Codec.encodeHex(Hash.sha160fromHex(redeemScript))}87';
        final TransactionOutput p2shUtxo = TransactionOutput.parse(
            '${Codec.encodeHex(Converter.intToLittleEndianBytes(100000, 8))}'
            '17$p2shScript');
        keyMap['inputs'][1]['01'] = p2shUtxo.serialize();
        keyMap['inputs'][1]['07'] = '16$redeemScript';

        final Transaction tx = Psbt.parse(Psbt.fromMap(keyMap).serialize())
            .getSignedTransaction(AddressType.p2wpkh,
                allowFinalizedInputs: true);

        expect(tx.inputs[1].scriptSig.rawSerialize(), '16$redeemScript');
        expect(tx.inputs[1].witnessList, psbt.inputs[1].finalScriptWitness);
        // Serialized as length 0x17, then the push of the redeem script.
        expect(tx.serialize(), contains('1716$redeemScript'));
      });

      test('payjoin: extracts a multisig vault spend beside a foreign input',
          () {
        final MultisignatureVault multisig = WalletFixture.p2wshVault();
        final Psbt psbt = Psbt.parse(multisig.addSignatureToPsbt(
            PayjoinFixture.build(multisig, inputs: [
              PayjoinFixture.foreignInput(
                  PayjoinFixture.counterpartyVault(), 0),
              OwnedInput(PayjoinFixture.ownedUtxo(multisig, 0)),
            ], outputs: [
              OwnedOutput(150000, '${multisig.derivationPath}/0/3'),
              ForeignOutput(49000, UtxoFixture.receiveAddress),
            ]).serialize(),
            allowFinalizedForeignInputs: true));

        expectValidExtraction(psbt, AddressType.p2wsh);
        expectValidExtraction(psbt.finalizeInputs(), AddressType.p2wsh);
      });

      test('payjoin: extracts a Taproot vault spend beside foreign inputs', () {
        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        final Psbt psbt = Psbt.parse(taproot.addSignatureToPsbt(
            PayjoinFixture.build(taproot, inputs: [
              OwnedInput(PayjoinFixture.ownedUtxo(taproot, 0)),
              PayjoinFixture.foreignInput(
                  PayjoinFixture.taprootCounterpartyVault(), 0),
              PayjoinFixture.foreignInput(
                  PayjoinFixture.counterpartyVault(), 0),
            ], outputs: [
              OwnedOutput(250000, '${taproot.derivationPath}/0/3'),
              ForeignOutput(49000, UtxoFixture.receiveAddress),
            ]).serialize(),
            allowFinalizedForeignInputs: true));

        expectValidExtraction(psbt, AddressType.p2tr);
      });

      test('payjoin: extracts beside a foreign single-key P2WSH input', () {
        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        final Psbt psbt = _payjoinTaprootProposal(taproot);
        final Map<String, dynamic> keyMap = psbt.toKeyMap();
        final String witnessScript = '21${'02${'11' * 32}'}ac';
        final String signature = '30${'22' * 70}01';
        keyMap['inputs'][1]['01'] = TransactionOutput.parse(
                '${Codec.encodeHex(Converter.intToLittleEndianBytes(100000, 8))}'
                '220020${Hash.sha256fromHex(witnessScript)}')
            .serialize();
        keyMap['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness([signature, witnessScript]);
        final Psbt signed = Psbt.parse(taproot.addSignatureToPsbt(
            Psbt.fromMap(keyMap).serialize(),
            allowFinalizedForeignInputs: true));

        final Transaction tx = signed.getSignedTransaction(AddressType.p2tr,
            allowFinalizedInputs: true);

        expect(tx.inputs[1].witnessList, [signature, witnessScript]);
      });

      test('payjoin: extracts beside a foreign signature with another sighash',
          () {
        final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
        final Psbt psbt = _payjoinTaprootProposal(taproot);
        final Psbt signed = Psbt.parse(taproot.addSignatureToPsbt(
            psbt.serialize(),
            allowFinalizedForeignInputs: true));
        final Map<String, dynamic> keyMap = signed.toKeyMap();
        final String signature =
            '${signed.inputs[1].finalScriptWitness!.single.substring(0, 128)}83';
        keyMap['inputs'][1]['08'] =
            PayjoinFixture.serializeWitness([signature]);

        final Transaction tx = Psbt.parse(Psbt.fromMap(keyMap).serialize())
            .getSignedTransaction(AddressType.p2tr, allowFinalizedInputs: true);

        expect(tx.inputs[1].witnessList, [signature]);
      });
    });

    group('validateSignature', () {
      test('Validate signature for psbt (segwit)', () {
        expect(
            unsignedPsbt.validateSignature(
                0,
                '3045022100de494cd0a05a5621d8303a024130fc43550af2ec456de026174c542dfb1706e5022037f358ddba9025abc70d19693014304158eda80877e00f4b9cea86d18d4fad9801',
                '0246c18ea7c5624b87e5f65a60842c9a22b27ae7e3630a95abeb35455259761824'),
            true);
      });
      test('Validate signature for psbt (taproot)', () {
        final Psbt signedPsbt = PsbtFixture.p2trKeyPathSigned();
        final PsbtInput input = signedPsbt.inputs[0];
        expect(input.tapKeySig, isNotNull);

        final Uint8List outputKey =
            input.witnessUtxo!.scriptPubKey.commands[1] as Uint8List;
        final String outputKeyHex = Codec.encodeHex(outputKey);
        expect(signedPsbt.validateSignature(0, input.tapKeySig!, outputKeyHex),
            true);
      });
    });

    group('isSigned', () {
      group('Check if psbt is signed', () {
        test('Check if psbt is signed (segwit)', () {
          SingleSignatureVault vault = WalletFixture.p2wpkhVault();
          Psbt unsignedPsbt = PsbtFixture.p2wpkhUnsigned();
          Psbt signedPsbt = PsbtFixture.p2wpkhSigned();

          expect(unsignedPsbt.isSigned(vault.keyStore), false);
          expect(signedPsbt.isSigned(vault.keyStore), true);
        });
        test('Check if psbt is signed (taproot)', () {
          TaprootVault vault = WalletFixture.p2trKeyPathVault();
          Psbt unsignedPsbt = PsbtFixture.p2trKeyPathUnsigned();
          Psbt signedPsbt = PsbtFixture.p2trKeyPathSigned();

          expect(
              unsignedPsbt.isSigned(vault.keyStoreList[0],
                  isKeyPathSpending: true),
              false);
          expect(
              signedPsbt.isSigned(vault.keyStoreList[0],
                  isKeyPathSpending: true),
              true);
        });
      });

      test('payjoin: looks past a leading foreign input', () {
        final Psbt unsigned = PayjoinFixture.receiverProposal();
        final Psbt signed = Psbt.parse(vault.addSignatureToPsbt(
            unsigned.serialize(),
            allowFinalizedForeignInputs: true));

        expect(unsigned.isSigned(vault.keyStore), isFalse);
        expect(signed.isSigned(vault.keyStore), isTrue);
      });

      group('hasPublicKeyInPsbt', () {
        test('payjoin: finds our key behind a leading foreign input', () {
          final String psbt = PayjoinFixture.receiverProposal().serialize();

          expect(vault.keyStore.hasPublicKeyInPsbt(psbt), isTrue);
          expect(vault.hasPublicKeyInPsbt(psbt), isTrue);
          expect(
              PayjoinFixture.counterpartyVault()
                  .keyStore
                  .hasPublicKeyInPsbt(psbt),
              isFalse);
        });
      });

      group('validateSingleSignaturePolicy', () {
        test('payjoin: rejects foreign inputs by default', () {
          for (final Psbt psbt in [
            PayjoinFixture.senderProposal(),
            PayjoinFixture.receiverProposal()
          ]) {
            expect(
                () => psbt.validateSingleSignaturePolicy(vault),
                throwsA(isA<PsbtException>().having(
                    (e) => e.code, 'code', PsbtErrorCode.missingMetadata)));
          }
        });

        test('payjoin: accepts finalized foreign inputs when allowed', () {
          for (final Psbt psbt in [
            PayjoinFixture.senderProposal(),
            PayjoinFixture.receiverProposal()
          ]) {
            expect(
                () => psbt.validateSingleSignaturePolicy(vault,
                    allowFinalizedForeignInputs: true),
                returnsNormally);
          }
        });

        test('payjoin: accepts a finalized foreign Taproot input when allowed',
            () {
          final Psbt psbt = PayjoinFixture.senderProposal(
              foreignSigner: PayjoinFixture.taprootCounterpartyVault());

          expect(
              () => psbt.validateSingleSignaturePolicy(vault,
                  allowFinalizedForeignInputs: true),
              returnsNormally);
        });

        test('payjoin: still rejects an unfinalized input without derivations',
            () {
          final Map<String, dynamic> keyMap =
              PayjoinFixture.senderProposal().toKeyMap();
          keyMap['inputs'][1].remove('08');
          final Psbt psbt = Psbt.fromMap(keyMap);

          expect(
              () => psbt.validateSingleSignaturePolicy(vault,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()
                  .having((e) => e.code, 'code', PsbtErrorCode.missingMetadata)
                  .having((e) => e.inputIndex, 'inputIndex', 1)));
        });

        test('payjoin: checks a finalized input that claims our fingerprint',
            () {
          final Map<String, dynamic> keyMap =
              PayjoinFixture.senderProposal().toKeyMap();
          // A forged key under our fingerprint and path, on a finalized input.
          final String forgedKey = PayjoinFixture.counterpartyVault()
              .keyStore
              .getPublicKey(0, isChange: false);
          final String ourDerivation =
              (keyMap['inputs'][0] as Map<String, dynamic>)
                  .entries
                  .firstWhere((entry) => entry.key.startsWith('06'))
                  .value;
          keyMap['inputs'][1]['06$forgedKey'] = ourDerivation;
          final Psbt psbt = Psbt.fromMap(keyMap);

          expect(
              () => psbt.validateSingleSignaturePolicy(vault,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()
                  .having((e) => e.code, 'code', PsbtErrorCode.signerMismatch)
                  .having((e) => e.inputIndex, 'inputIndex', 1)));
        });

        test('payjoin: checks an owned input whose witness UTXO was swapped',
            () {
          final Map<String, dynamic> keyMap =
              PayjoinFixture.senderProposal().toKeyMap();
          keyMap['inputs'][2]['01'] = keyMap['inputs'][1]['01'];
          final Psbt psbt = Psbt.fromMap(keyMap);

          expect(
              () => psbt.validateSingleSignaturePolicy(vault,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()
                  .having((e) => e.code, 'code', PsbtErrorCode.utxoMismatch)
                  .having((e) => e.inputIndex, 'inputIndex', 2)));
        });

        test('payjoin: requires at least one owned input', () {
          final SingleSignatureVault counterparty =
              PayjoinFixture.counterpartyVault();
          final Psbt psbt = PayjoinFixture.build(vault, inputs: [
            PayjoinFixture.foreignInput(counterparty, 0),
            PayjoinFixture.foreignInput(counterparty, 1),
          ], outputs: [
            OwnedOutput(150000, '${vault.derivationPath}/0/3'),
          ]);

          expect(
              () => psbt.validateSingleSignaturePolicy(vault,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()));
        });
      });

      group('validateMultisignaturePolicy', () {
        test('payjoin: checks a finalized input that claims our fingerprint',
            () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final Psbt psbt = _payjoinMultisigProposal(multisig);
          final Map<String, dynamic> keyMap = psbt.toKeyMap();
          final String forgedKey = PayjoinFixture.counterpartyVault()
              .keyStore
              .getPublicKey(0, isChange: false);
          final String ourDerivation =
              (keyMap['inputs'][1] as Map<String, dynamic>)
                  .entries
                  .firstWhere((entry) => entry.key.startsWith('06'))
                  .value;
          keyMap['inputs'][0]['06$forgedKey'] = ourDerivation;

          // The forged input counts as ours, so it is checked like ours and fails
          // (here already on its type, which has no witness script).
          final Psbt forged = Psbt.fromMap(keyMap);

          expect(
              () => forged.validateMultisignaturePolicy(multisig,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()));
          expect(
              forged.matchesVault(multisig, allowFinalizedForeignInputs: true),
              isFalse);
        });

        test('payjoin: requires at least one owned input', () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final SingleSignatureVault counterparty =
              PayjoinFixture.counterpartyVault();
          final Psbt foreignOnly = PayjoinFixture.build(multisig,
              inputs: [
                PayjoinFixture.foreignInput(counterparty, 0),
                PayjoinFixture.foreignInput(counterparty, 1),
              ],
              outputs: [OwnedOutput(150000, '${multisig.derivationPath}/0/3')],
              globalsFrom: multisig);

          expect(
              () => foreignOnly.validateMultisignaturePolicy(multisig,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()));
          expect(
              foreignOnly.matchesVault(multisig,
                  allowFinalizedForeignInputs: true),
              isFalse);
        });
      });

      group('validateTaprootPolicy', () {
        test('payjoin: checks a finalized input that claims our fingerprint',
            () {
          final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
          final Psbt psbt = _payjoinTaprootProposal(taproot);
          final Map<String, dynamic> keyMap = psbt.toKeyMap();
          final String forgedKey = PayjoinFixture.taprootCounterpartyVault()
              .keyStoreList
              .single
              .getPublicKey(0, isChange: false, isXOnly: true);
          final MapEntry<String, dynamic> ourDerivation =
              (keyMap['inputs'][0] as Map<String, dynamic>)
                  .entries
                  .firstWhere((entry) => entry.key.startsWith('16'));
          keyMap['inputs'][1]['16$forgedKey'] = ourDerivation.value;

          expect(
              () => Psbt.fromMap(keyMap).validateTaprootPolicy(taproot,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()
                  .having((e) => e.inputIndex, 'inputIndex', 1)));
        });

        test('payjoin: requires at least one owned input', () {
          final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
          final TaprootVault counterparty =
              PayjoinFixture.taprootCounterpartyVault();
          final Psbt foreignOnly = PayjoinFixture.build(taproot,
              inputs: [
                PayjoinFixture.foreignInput(counterparty, 0),
                PayjoinFixture.foreignInput(counterparty, 1),
              ],
              outputs: [OwnedOutput(150000, '${taproot.derivationPath}/0/3')],
              globalsFrom: taproot);

          expect(
              () => foreignOnly.validateTaprootPolicy(taproot,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()));
          expect(
              foreignOnly.matchesVault(taproot,
                  allowFinalizedForeignInputs: true),
              isFalse);
        });

        test('payjoin: requires the witness UTXO of a foreign input', () {
          final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
          final Psbt psbt = _payjoinTaprootProposal(taproot);
          // BIP 341 signature hashes commit to every input's prevout.
          final Map<String, dynamic> keyMap = psbt.toKeyMap();
          keyMap['inputs'][1].remove('01');

          expect(
              () => Psbt.fromMap(keyMap).validateTaprootPolicy(taproot,
                  allowFinalizedForeignInputs: true),
              throwsA(isA<PsbtException>()
                  .having((e) => e.code, 'code', PsbtErrorCode.missingMetadata)
                  .having((e) => e.inputIndex, 'inputIndex', 1)));
        });
      });

      group('addSignatureToPsbt', () {
        test('payjoin: rejects foreign inputs by default', () {
          final String psbt = PayjoinFixture.senderProposal().serialize();

          expect(() => vault.addSignatureToPsbt(psbt),
              throwsA(isA<PsbtException>()));
          expect(
              () => vault.keyStore.addSignatureToPsbt(psbt, AddressType.p2wpkh),
              throwsA(isA<PsbtException>()));
        });

        test(
            'payjoin: validates but does not sign a finalized input that names our key',
            () {
          final Map<String, dynamic> keyMap =
              PayjoinFixture.senderProposal().toKeyMap();
          keyMap['inputs'][0]['08'] = keyMap['inputs'][1]['08'];
          final Psbt psbt = Psbt.parse(Psbt.fromMap(keyMap).serialize());

          expect(psbt.inputs[0].isFinalized, isTrue);
          expect(psbt.inputs[0].bip32Derivation, isNotNull);
          expect(
              () => psbt.validateSingleSignaturePolicy(vault,
                  allowFinalizedForeignInputs: true),
              returnsNormally);

          final Psbt signed = Psbt.parse(vault.addSignatureToPsbt(
              psbt.serialize(),
              allowFinalizedForeignInputs: true));

          expect(signed.inputs[0].partialSig, isEmpty);
          expect(signed.inputs[0].finalScriptWitness,
              psbt.inputs[0].finalScriptWitness);
          expect(signed.inputs[2].partialSig, hasLength(1));
        });

        for (final (String name, Psbt Function() build, List<int> owned) in [
          ('sender', PayjoinFixture.senderProposal, [0, 2]),
          ('receiver', PayjoinFixture.receiverProposal, [2]),
        ]) {
          test('payjoin: signs only our inputs of the $name proposal', () {
            final Psbt unsigned = build();
            for (final String signed in [
              vault.addSignatureToPsbt(unsigned.serialize(),
                  allowFinalizedForeignInputs: true),
              vault.keyStore.addSignatureToPsbt(
                  unsigned.serialize(), AddressType.p2wpkh,
                  allowFinalizedForeignInputs: true),
            ]) {
              final Psbt psbt = Psbt.parse(signed);
              for (int i = 0; i < psbt.inputs.length; i++) {
                if (owned.contains(i)) {
                  final Signature signature = psbt.inputs[i].partialSig!.single;
                  expect(
                      psbt.validateSignature(
                          i, signature.signature, signature.publicKey),
                      isTrue);
                } else {
                  expect(psbt.inputs[i].partialSig, isEmpty);
                  expect(psbt.inputs[i].finalScriptWitness,
                      unsigned.inputs[i].finalScriptWitness);
                }
              }
            }
          });
        }

        test('payjoin: signs only our inputs', () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final Psbt psbt = _payjoinMultisigProposal(multisig);
          expect(() => multisig.addSignatureToPsbt(psbt.serialize()),
              throwsA(isA<PsbtException>()));

          final Psbt signed = Psbt.parse(multisig.addSignatureToPsbt(
              psbt.serialize(),
              allowFinalizedForeignInputs: true));

          expect(signed.inputs[0].partialSig, isEmpty);
          expect(signed.inputs[1].partialSig, hasLength(2));
        });

        test('payjoin: signs only our key-path inputs', () {
          final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
          final Psbt psbt = _payjoinTaprootProposal(taproot);
          expect(() => taproot.addSignatureToPsbt(psbt.serialize()),
              throwsA(isA<PsbtException>()));

          final Psbt signed = Psbt.parse(taproot.addSignatureToPsbt(
              psbt.serialize(),
              allowFinalizedForeignInputs: true));

          expect(signed.inputs[0].tapKeySig, isNotNull);
          expect(signed.inputs[1].tapKeySig, isNull);
          expect(signed.inputs[1].finalScriptWitness,
              psbt.inputs[1].finalScriptWitness);
        });
      });

      group('finalizeInputs', () {
        late Psbt original;
        setUp(() {
          original = PayjoinFixture.build(vault, inputs: [
            OwnedInput(PayjoinFixture.ownedUtxo(vault, 0)),
            OwnedInput(PayjoinFixture.ownedUtxo(vault, 1)),
          ], outputs: [
            ForeignOutput(
                150000, PayjoinFixture.counterpartyVault().getAddress(5)),
            OwnedOutput(49000, '${vault.derivationPath}/1/1'),
          ]);
        });

        Psbt sign(Psbt psbt) =>
            Psbt.parse(vault.addSignatureToPsbt(psbt.serialize(),
                allowFinalizedForeignInputs: true));

        test('payjoin: writes P2WPKH witnesses and clears signing data', () {
          final Psbt signed = sign(original);
          final List<Signature> signatures =
              signed.inputs.map((input) => input.partialSig!.single).toList();

          final Psbt finalized =
              Psbt.parse(signed.finalizeInputs().serialize());

          for (int i = 0; i < finalized.inputs.length; i++) {
            final PsbtInput input = finalized.inputs[i];
            expect(input.finalScriptWitness,
                [signatures[i].signature, signatures[i].publicKey]);
            expect(input.partialSig, isEmpty);
            expect(input.bip32Derivation, isNull);
            expect(input.sighashType, isNull);
            expect(input.witnessUtxo!.serialize(),
                original.inputs[i].witnessUtxo!.serialize());
          }
          expect(_spendIsValid(finalized), isTrue);
        });

        test('payjoin: keeps derivations on request', () {
          final Psbt finalized = Psbt.parse(
              sign(original).finalizeInputs(keepDerivations: true).serialize());

          for (final PsbtInput input in finalized.inputs) {
            expect(input.isFinalized, isTrue);
            expect(input.partialSig, isEmpty);
            expect(input.bip32Derivation, hasLength(1));
          }
          expect(finalized.matchesVault(vault), isTrue);
        });

        test('payjoin: leaves foreign inputs untouched', () {
          final Psbt proposal = PayjoinFixture.receiverProposal();
          final Map<String, dynamic> foreignMaps = {
            for (final int i in [0, 1])
              '$i': Map<String, dynamic>.from(proposal.toKeyMap()['inputs'][i])
          };

          final Psbt finalized =
              Psbt.parse(sign(proposal).finalizeInputs().serialize());

          for (final int i in [0, 1]) {
            expect(finalized.toKeyMap()['inputs'][i], foreignMaps['$i']);
          }
          expect(finalized.inputs[2].isFinalized, isTrue);
          expect(_spendIsValid(finalized), isTrue);
        });

        test(
            'payjoin: fails without changing the PSBT when an input is unsigned',
            () {
          final Psbt partlySigned = sign(original);
          (partlySigned.toKeyMap()['inputs'][1] as Map<String, dynamic>)
              .removeWhere((key, _) => key.startsWith('02'));
          final Psbt psbt =
              Psbt.parse(Psbt.fromMap(partlySigned.toKeyMap()).serialize());
          final String before = psbt.serialize();

          expect(
              () => psbt.finalizeInputs(),
              throwsA(isA<PsbtException>()
                  .having((e) => e.code, 'code',
                      PsbtErrorCode.insufficientSignatures)
                  .having((e) => e.inputIndex, 'inputIndex', 1)));
          expect(psbt.serialize(), before);
        });

        test('payjoin: rejects an invalid signature', () {
          final Psbt signed = sign(original);
          final Map<String, dynamic> input0 = signed.toKeyMap()['inputs'][0];
          final Map<String, dynamic> input1 = signed.toKeyMap()['inputs'][1];
          final String key0 = input0.keys.firstWhere((k) => k.startsWith('02'));
          final String key1 = input1.keys.firstWhere((k) => k.startsWith('02'));
          // Input 1's signature under input 0's key: well-formed, wrong digest.
          input0[key0] = input1[key1];
          final Psbt psbt =
              Psbt.parse(Psbt.fromMap(signed.toKeyMap()).serialize());

          expect(
              () => psbt.finalizeInputs(),
              throwsA(isA<PsbtException>()
                  .having((e) => e.code, 'code', PsbtErrorCode.invalidSignature)
                  .having((e) => e.inputIndex, 'inputIndex', 0)));
        });

        test('payjoin: writes P2WSH multisig witnesses in script key order',
            () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final Psbt psbt = PayjoinFixture.build(multisig, inputs: [
            PayjoinFixture.foreignInput(PayjoinFixture.counterpartyVault(), 0),
            OwnedInput(PayjoinFixture.ownedUtxo(multisig, 0)),
          ], outputs: [
            OwnedOutput(150000, '${multisig.derivationPath}/0/3'),
            ForeignOutput(49000, UtxoFixture.receiveAddress),
          ]);
          final Psbt signed = Psbt.parse(multisig.addSignatureToPsbt(
              psbt.serialize(),
              allowFinalizedForeignInputs: true));
          final MultisignatureScript witnessScript =
              signed.inputs[1].witnessScript!;
          final Map<String, String> signatureByKey = {
            for (final Signature signature in signed.inputs[1].partialSig!)
              signature.publicKey: signature.signature
          };
          final List<String> expectedSignatures = witnessScript
              .getPublicKeys()
              .map((key) => signatureByKey[Codec.encodeHex(key)])
              .nonNulls
              .toList();

          final Psbt finalized =
              Psbt.parse(signed.finalizeInputs().serialize());

          expect(finalized.inputs[1].finalScriptWitness, [
            '00',
            ...expectedSignatures,
            witnessScript.rawSerialize(),
          ]);
          expect(finalized.inputs[1].witnessScript, isNull);
          expect(
              finalized.toKeyMap()['inputs'][0], psbt.toKeyMap()['inputs'][0]);
          expect(_spendIsValid(finalized), isTrue);
        });

        Psbt reparse(Map<String, dynamic> keyMap) =>
            Psbt.parse(Psbt.fromMap(keyMap).serialize());

        // A signed P2WSH multisig PSBT: input 0 is the counterparty's, input 1 ours.
        Psbt signedMultisig(MultisignatureVault multisig) {
          final Psbt psbt = PayjoinFixture.build(multisig, inputs: [
            PayjoinFixture.foreignInput(PayjoinFixture.counterpartyVault(), 0),
            OwnedInput(PayjoinFixture.ownedUtxo(multisig, 0)),
          ], outputs: [
            OwnedOutput(150000, '${multisig.derivationPath}/0/3'),
            ForeignOutput(49000, UtxoFixture.receiveAddress),
          ]);
          return Psbt.parse(multisig.addSignatureToPsbt(psbt.serialize(),
              allowFinalizedForeignInputs: true));
        }

        Matcher failsWith(PsbtErrorCode code, int inputIndex) =>
            throwsA(isA<PsbtException>()
                .having((e) => e.code, 'code', code)
                .having((e) => e.inputIndex, 'inputIndex', inputIndex));

        test('payjoin: rejects a multisig input short of signatures', () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final Map<String, dynamic> keyMap =
              signedMultisig(multisig).toKeyMap();
          final Map<String, dynamic> input = keyMap['inputs'][1];
          expect(input.keys.where((key) => key.startsWith('02')), hasLength(2));
          input.remove(input.keys.firstWhere((key) => key.startsWith('02')));
          final Psbt psbt = reparse(keyMap);
          final String before = psbt.serialize();

          expect(() => psbt.finalizeInputs(),
              failsWith(PsbtErrorCode.insufficientSignatures, 1));
          expect(psbt.serialize(), before);
        });

        test('payjoin: rejects an invalid multisig signature', () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final Map<String, dynamic> keyMap =
              signedMultisig(multisig).toKeyMap();
          final Map<String, dynamic> input = keyMap['inputs'][1];
          final List<String> keys =
              input.keys.where((key) => key.startsWith('02')).toList();
          // Each signature under the other key: well-formed, wrong for its key.
          final dynamic first = input[keys[0]];
          input[keys[0]] = input[keys[1]];
          input[keys[1]] = first;
          final Psbt psbt = reparse(keyMap);

          expect(() => psbt.finalizeInputs(),
              failsWith(PsbtErrorCode.invalidSignature, 1));
        });

        test('payjoin: rejects a multisig input without its witness script',
            () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final Map<String, dynamic> keyMap =
              signedMultisig(multisig).toKeyMap();
          (keyMap['inputs'][1] as Map<String, dynamic>).remove('05');
          final Psbt psbt = reparse(keyMap);

          expect(() => psbt.finalizeInputs(),
              failsWith(PsbtErrorCode.missingMetadata, 1));
        });

        test(
            'payjoin: rejects a witness UTXO that does not commit to the witness script',
            () {
          final MultisignatureVault multisig = WalletFixture.p2wshVault();
          final Psbt signed = signedMultisig(multisig);
          final Map<String, dynamic> keyMap = signed.toKeyMap();
          final String amount = Codec.encodeHex(
              Converter.intToLittleEndianBytes(
                  signed.inputs[1].witnessUtxo!.amount, 8));
          keyMap['inputs'][1]['01'] =
              TransactionOutput.parse('${amount}220020${'ab' * 32}')
                  .serialize();
          final Psbt psbt = reparse(keyMap);

          expect(() => psbt.finalizeInputs(),
              failsWith(PsbtErrorCode.utxoMismatch, 1));
        });

        test('payjoin: rejects an input without its witness UTXO', () {
          final Map<String, dynamic> keyMap = sign(original).toKeyMap();
          (keyMap['inputs'][0] as Map<String, dynamic>).remove('01');
          final Psbt psbt = reparse(keyMap);

          expect(() => psbt.finalizeInputs(),
              failsWith(PsbtErrorCode.missingMetadata, 0));
        });

        test('payjoin: rejects a signature that is not SIGHASH_ALL', () {
          final Map<String, dynamic> keyMap = sign(original).toKeyMap();
          final Map<String, dynamic> input = keyMap['inputs'][0];
          final String key =
              input.keys.firstWhere((key) => key.startsWith('02'));
          final String signature = input[key];
          // Same signature, sighash byte changed: ALL (01) to NONE (02).
          input[key] = '${signature.substring(0, signature.length - 2)}02';
          final Psbt psbt = reparse(keyMap);

          expect(() => psbt.finalizeInputs(),
              failsWith(PsbtErrorCode.invalidSignature, 0));
        });

        test('payjoin: rejects an input signed by another key', () {
          final Map<String, dynamic> keyMap = sign(original).toKeyMap();
          final Map<String, dynamic> input = keyMap['inputs'][0];
          final String key =
              input.keys.firstWhere((key) => key.startsWith('02'));
          final String otherKey = PayjoinFixture.counterpartyVault()
              .keyStore
              .getPublicKey(0, isChange: false);
          input['02$otherKey'] = input.remove(key);
          final Psbt psbt = reparse(keyMap);

          expect(() => psbt.finalizeInputs(),
              failsWith(PsbtErrorCode.insufficientSignatures, 0));
        });

        test(
            'payjoin: does not finalize an input that is neither P2WPKH nor P2WSH',
            () {
          final Map<String, dynamic> keyMap = sign(original).toKeyMap();
          final String amount = Codec.encodeHex(
              Converter.intToLittleEndianBytes(
                  original.inputs[0].witnessUtxo!.amount, 8));
          keyMap['inputs'][0]['01'] =
              TransactionOutput.parse('${amount}1976a914${'11' * 20}88ac')
                  .serialize();
          final Psbt psbt = reparse(keyMap);

          expect(() => psbt.finalizeInputs(), throwsUnsupportedError);
        });

        test('payjoin: finalizing twice changes nothing the second time', () {
          final String once = sign(original).finalizeInputs().serialize();

          expect(Psbt.parse(once).finalizeInputs().serialize(), once);
        });

        test('payjoin: does not finalize Taproot inputs', () {
          final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
          final Psbt signed = Psbt.parse(taproot.addSignatureToPsbt(
              PsbtFixture.p2trKeyPathUnsigned().serialize()));

          expect(() => signed.finalizeInputs(), throwsUnsupportedError);
        });

        group('round trip', () {
          late Psbt original;
          late ForeignInput receiverInput;
          setUp(() {
            final Transaction tx = Transaction.forSinglePayment([
              PayjoinFixture.ownedUtxo(vault, 0),
              PayjoinFixture.ownedUtxo(vault, 1)
            ], PayjoinFixture.counterpartyVault().getAddress(5),
                '${vault.derivationPath}/1/1', 150000, 2, vault);
            final Psbt unsigned = Psbt.fromTransaction(tx, vault);
            original = Psbt.parse(
                Psbt.parse(vault.addSignatureToPsbt(unsigned.serialize()))
                    .finalizeInputs(keepDerivations: true)
                    .serialize());
            receiverInput = PayjoinFixture.foreignInput(
                PayjoinFixture.counterpartyVault(), 0,
                amount: 70000);
          });

          test('payjoin: signs, finalizes and extracts the sender side', () {
            // The Original is a broadcastable fallback on its own.
            final Transaction fallback = original.getSignedTransaction(
                vault.addressType,
                allowFinalizedInputs: true);
            expect(
                fallback.validateSpend(original.inputs
                    .map((input) => input.witnessUtxo!)
                    .toList()),
                isTrue);

            final Psbt proposal = PayjoinFixture.receiverContribution(
                original, receiverInput,
                inputIndex: 1, outputIndex: 0, receiverFee: 300);
            expect(proposal.matchesVault(vault), isFalse);
            expect(
                proposal.matchesVault(vault, allowFinalizedForeignInputs: true),
                isTrue);
            expect(proposal.netAmount(vault), original.netAmount(vault));
            expect(proposal.unsignedTransaction!.outputs[0].amount,
                150000 + 70000 - 300);

            final Psbt signed = Psbt.parse(vault.addSignatureToPsbt(
                proposal.serialize(),
                allowFinalizedForeignInputs: true));
            final Psbt finalized =
                Psbt.parse(signed.finalizeInputs().serialize());
            final Transaction payjoin = finalized.getSignedTransaction(
                vault.addressType,
                allowFinalizedInputs: true);

            expect(payjoin.inputs, hasLength(3));
            expect(payjoin.inputs[1].witnessList,
                proposal.inputs[1].finalScriptWitness);
            expect(
                payjoin.validateSpend(finalized.inputs
                    .map((input) => input.witnessUtxo!)
                    .toList()),
                isTrue);
            expect(_spendIsValid(finalized), isTrue);
          });

          test('payjoin: needs the derivations kept on the Original', () {
            final Psbt strictOriginal = Psbt.parse(Psbt.parse(
                    vault.addSignatureToPsbt(Psbt.fromTransaction(
                            Transaction.forSinglePayment(
                                [
                                  PayjoinFixture.ownedUtxo(vault, 0),
                                  PayjoinFixture.ownedUtxo(vault, 1)
                                ],
                                PayjoinFixture.counterpartyVault()
                                    .getAddress(5),
                                '${vault.derivationPath}/1/1',
                                150000,
                                2,
                                vault),
                            vault)
                        .serialize()))
                .finalizeInputs()
                .serialize());

            final Psbt proposal = PayjoinFixture.receiverContribution(
                strictOriginal, receiverInput,
                inputIndex: 1, outputIndex: 0);

            expect(
                proposal.matchesVault(vault, allowFinalizedForeignInputs: true),
                isFalse);
          });
        });
      });

      group('netAmount', () {
        test('payjoin: is our outputs minus our inputs', () {
          // Sender: spends 2 x 100000, keeps 149000 in change.
          expect(PayjoinFixture.senderProposal().netAmount(vault), -51000);
          // Receiver: spends 100000, receives 200000.
          expect(PayjoinFixture.receiverProposal().netAmount(vault), 100000);
        });

        test('payjoin: ignores the amount a foreign input claims', () {
          final Psbt proposal = PayjoinFixture.senderProposal();
          final Map<String, dynamic> keyMap = proposal.toKeyMap();
          final TransactionOutput claimed = proposal.inputs[1].witnessUtxo!;
          keyMap['inputs'][1]['01'] = TransactionOutput.forPayment(
                  claimed.amount - 50000, claimed.scriptPubKey.getAddress())
              .serialize();
          final Psbt lying = Psbt.fromMap(keyMap);

          expect(lying.netAmount(vault), proposal.netAmount(vault));
          expect(lying.fee, proposal.fee - 50000);
        });

        test('payjoin: counts addresses the caller recognises', () {
          final Psbt psbt = PayjoinFixture.build(vault, inputs: [
            OwnedInput(PayjoinFixture.ownedUtxo(vault, 0)),
            OwnedInput(PayjoinFixture.ownedUtxo(vault, 1)),
          ], outputs: [
            ForeignOutput(150000, vault.getAddress(9)),
            ForeignOutput(49000, UtxoFixture.receiveAddress),
          ]);
          final Map<String, dynamic> keyMap = psbt.toKeyMap();
          (keyMap['inputs'][1] as Map<String, dynamic>)
              .removeWhere((key, _) => key.startsWith('06'));
          final Psbt stripped = Psbt.fromMap(keyMap);
          final Set<String> known = {vault.getAddress(9), vault.getAddress(1)};

          expect(stripped.netAmount(vault), -100000);
          expect(stripped.netAmount(vault, isOwnedAddress: known.contains),
              -50000);
        });

        test('payjoin: fails clearly when our input lacks its witness UTXO',
            () {
          final Map<String, dynamic> keyMap =
              PayjoinFixture.senderProposal().toKeyMap();
          keyMap['inputs'][2].remove('01');

          expect(
              () => Psbt.fromMap(keyMap).netAmount(vault),
              throwsA(isA<PsbtException>()
                  .having((e) => e.code, 'code', PsbtErrorCode.missingMetadata)
                  .having((e) => e.inputIndex, 'inputIndex', 2)));
        });
      });
    });
  });
  group('PsbtInput', () {
    late PsbtInput input;
    late PsbtInput multisigInput;

    setUpAll(() {
      input = PsbtFixture.p2wpkhUnsigned().inputs[0];
      multisigInput = PsbtFixture.p2wshUnsigned().inputs[0];
    });

    group('witnessUtxo', () {
      test('Get witness utxo', () {
        expect(input.witnessUtxo!.serialize(),
            'a086010000000000160014b54542413855bca0894e855b7858cd07bca87b80');
      });
    });
    group('derivationPathList', () {
      test('Get derivation path list', () {
        expect(input.bip32Derivation![0].path, "m/84'/1'/0'/0/0");
        expect(multisigInput.bip32Derivation![0].path, "m/48'/1'/0'/2'/0/0");
      });
    });
    group('requiredSignature', () {
      test('Get number of required signature', () {
        expect(multisigInput.requiredSignature, 2);
      });
    });
    group('totalSigner', () {
      test('Get number of total signer', () {
        expect(multisigInput.totalSigner, 3);
      });
    });
    group('addPartialSig', () {
      test('Add signature into the psbt input', () {
        expect(
            () => multisigInput.addPartialSig(
                '3045022100d5bf91f97ad7ee474c320f821744a59d10bc225aa6709ee70f7776b53f28515702203d15ca1b7c7ebd44a7991868b99168ce9963e0dccc48ea47cce91a317a5cdae401',
                '02d6481c1e9ead3f86508ec5d4b515089ae40505f642901e078824184e910d3363'),
            returnsNormally);
      });
    });

    group('signatureList', () {
      test('reflects added signatures', () {
        final PsbtInput mutableInput = PsbtFixture.p2wpkhUnsigned().inputs[0];
        expect(mutableInput.signatureList, isEmpty);
        mutableInput.addPartialSig(
            '304402201627e63472fc39db307a5db0e0450748fc6ea876c6376da7b1885a7464f2441302206ea2e3257755efa6552d4cb2082a6a4595fdff512411f51785ab7453ad3c092001',
            mutableInput.derivationPathList.first.publicKey);
        expect(mutableInput.signatureList.length, 1);
      });
    });

    group('signedCount', () {
      test('reflects added signatures', () {
        final PsbtInput mutableInput = PsbtFixture.p2wpkhUnsigned().inputs[0];
        expect(mutableInput.signedCount, 0);
        mutableInput.addPartialSig(
            '304402201627e63472fc39db307a5db0e0450748fc6ea876c6376da7b1885a7464f2441302206ea2e3257755efa6552d4cb2082a6a4595fdff512411f51785ab7453ad3c092001',
            mutableInput.derivationPathList.first.publicKey);
        expect(mutableInput.signedCount, 1);
      });
    });

    group('addTapKeySig', () {
      test('updates tapKeySig', () {
        final PsbtInput tapInput = PsbtFixture.p2trKeyPathUnsigned().inputs[0];
        tapInput.addTapKeySig('aa' * 64);
        expect(tapInput.tapKeySig, isNotNull);
      });
    });

    group('addTapScriptSig', () {
      test('updates tapScriptSig', () {
        final PsbtInput tapInput = PsbtFixture.p2trKeyPathUnsigned().inputs[0];
        tapInput.addTapScriptSig('bb' * 64, '02${'11' * 32}');
        expect(tapInput.tapScriptSig, isNotNull);
      });
    });

    group('addMuSig2PubNonce', () {
      test('updates muSig2PubNonces', () {
        final PsbtInput tapInput = PsbtFixture.p2trKeyPathUnsigned().inputs[0];
        tapInput.addMuSig2PubNonce(
            '02${'22' * 32}', '03${'33' * 32}', '44' * 32, '55' * 66);
        expect(tapInput.muSig2PubNonces, isNotNull);
      });
    });

    group('addMuSig2PartialSig', () {
      test('updates muSig2PartialSigs', () {
        final PsbtInput tapInput = PsbtFixture.p2trKeyPathUnsigned().inputs[0];
        tapInput.addMuSig2PartialSig(
            '66' * 64, '02${'22' * 32}', '03${'33' * 32}', '44' * 32);
        expect(tapInput.muSig2PartialSigs, isNotNull);
      });
    });
    group('aggregatePublicNonce', () {
      //Test vector from : https://github.com/bitcoin/bips/blob/master/bip-0327/vectors/nonce_agg_vectors.json
      test('Get aggregated public nonce (case 1)', () {
        List<Uint8List> nonces = [
          Codec.decodeHex(
              "020151C80F435648DF67A22B749CD798CE54E0321D034B92B709B567D60A42E66603BA47FBC1834437B3212E89A84D8425E7BF12E0245D98262268EBDCB385D50641"),
          Codec.decodeHex(
              "03FF406FFD8ADB9CD29877E4985014F66A59F6CD01C0E88CAA8E5F3166B1F676A60248C264CDD57D3C24D79990B0F865674EB62A0F9018277A95011B41BFC193B833")
        ];

        expect(
            Codec.encodeHex(PsbtInput.aggregatePublicNonce(nonces))
                .toUpperCase(),
            '035FE1873B4F2967F52FEA4A06AD5A8ECCBE9D0FD73068012C894E2E87CCB5804B024725377345BDE0E9C33AF3C43C0A29A9249F2F2956FA8CFEB55C8573D0262DC8');
      });

      test('Get aggregated public nonce (case 2)', () {
        List<Uint8List> nonces = [
          Codec.decodeHex(
              "020151C80F435648DF67A22B749CD798CE54E0321D034B92B709B567D60A42E6660279BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798"),
          Codec.decodeHex(
              "03FF406FFD8ADB9CD29877E4985014F66A59F6CD01C0E88CAA8E5F3166B1F676A60379BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798")
        ];

        expect(
            Codec.encodeHex(PsbtInput.aggregatePublicNonce(nonces))
                .toUpperCase(),
            '035FE1873B4F2967F52FEA4A06AD5A8ECCBE9D0FD73068012C894E2E87CCB5804B000000000000000000000000000000000000000000000000000000000000000000');
      });
    });

    group('isFinalized', () {
      test('payjoin: foreign inputs are finalized and carry no derivations',
          () {
        final Psbt psbt = PayjoinFixture.senderProposal();

        expect(psbt.inputs[1].isFinalized, isTrue);
        expect(psbt.inputs[1].witnessUtxo, isNotNull);
        expect(psbt.inputs[1].bip32Derivation, isNull);
        expect(psbt.inputs[0].isFinalized, isFalse);
        expect(psbt.inputs[2].isFinalized, isFalse);
      });

      test('payjoin: final_script_sig marks an input finalized', () {
        final Map<String, dynamic> keyMap =
            PayjoinFixture.senderProposal().toKeyMap();
        keyMap['inputs'][1]
          ..remove('08')
          ..['07'] = '160014${'ab' * 20}';
        final Psbt psbt = Psbt.parse(Psbt.fromMap(keyMap).serialize());

        expect(psbt.inputs[1].finalScriptSig, '160014${'ab' * 20}');
        expect(psbt.inputs[1].isFinalized, isTrue);
      });
    });
  });
  group('PsbtOutput', () {
    late PsbtOutput output;
    late PsbtOutput multisigOutput;
    late PsbtOutput multisigChangeOutput;
    late PsbtOutput parsedPsbtOutput;
    late SingleSignatureVault wallet;
    late MultisignatureVault multisigWallet;

    setUpAll(() {
      wallet = WalletFixture.p2wpkhVault();
      multisigWallet = WalletFixture.p2wshVault();
      output = PsbtFixture.p2wpkhUnsigned().outputs[0];
      final Psbt multisigPsbt = PsbtFixture.p2wshUnsigned();
      multisigOutput = multisigPsbt.outputs[0];
      multisigChangeOutput = multisigPsbt.outputs[1];
      String psbtString =
          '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';
      parsedPsbtOutput = Psbt.parse(psbtString).outputs[0];
    });
    group('derivationPath', () {
      test('Get derivation path from psbt output', () {
        expect(
            parsedPsbtOutput.bip32Derivations.single.path, "m/84'/1'/0'/0/0");
      });

      test('preserves every multisig output derivation path', () {
        expect(multisigChangeOutput.bip32Derivations, hasLength(3));
        expect(
            multisigChangeOutput.bip32Derivations
                .map((derivation) => derivation.path)
                .toSet(),
            {"m/48'/1'/0'/2'/1/1"});
      });
    });
    group('amount', () {
      test('Get amount of psbt output', () {
        expect(multisigOutput.outAmount, 15000);
      });
    });
    group('outAddress', () {
      test('Get address of psbt output', () {
        expect(output.outAddress, 'tb1qcjx6kazryh26wzpr2p66w2s0f7nv29n07fx05a');
      });
    });
    group('isOwned', () {
      test('is true only for an output owned by the supplied wallet', () {
        expect(output.isOwnedBy(wallet), false);
        expect(multisigOutput.isOwnedBy(multisigWallet), false);
        expect(multisigChangeOutput.isOwnedBy(multisigWallet), true);
      });
    });
    group('isChange', () {
      test('is true only for an owned output on the change branch', () {
        expect(output.isChange(wallet), false);
        expect(multisigOutput.isChange(multisigWallet), false);
        expect(multisigChangeOutput.isChange(multisigWallet), true);
      });

      test('rejects a foreign address with forged change derivations', () {
        final forgedOutput = PsbtOutput(multisigChangeOutput.bip32Derivations,
            multisigOutput.outAmount, multisigOutput.outScript);

        expect(forgedOutput.isOwnedBy(multisigWallet), false);
        expect(forgedOutput.isChange(multisigWallet), false);
      });
    });
  });
  group('DerivationPath', () {
    late PsbtOutput parsedPsbtOutput;

    setUpAll(() {
      String psbtString =
          'cHNidP8BANgBAAAAAiA1xcd/piDGOrEAk0EkJ1R+w+u3t6kUa1I0Gt3cB94UDAAAAAD9////+uZSyCfH79Q3JxE8H0ISJfFzHw7Lg/hdJeJqKOS514QAAAAAAP3///8ETAQAAAAAAAAWABS1RUJBOFW8oIlOhVt4WM0HvKh7gBQFAAAAAAAAFgAU8UwR/kro9gqHyc7Ff4JC+m6UksmwBAAAAAAAABYAFMSNq3RDJdWnCCNQdacqD0+mxRZvsNsAAAAAAAAWABTxTBH+Suj2CofJzsV/gkL6bpSSybVxJwAAAQD9PQgCAAAAAAEBl1faOpIUOOE39O7nc7wFaoI4EDvr6YWEZrSjR3nk0kYBAAAAAP3///870AcAAAAAAAAiUSB41ZeH6VY4dmYbYjG7WKOXClvXIovKRehsufx5fZB3Gk4bAAAAAAAAFgAUmuFp100YfbVWMgPYWUymepQJaQhOGwAAAAAAABYAFNTc2WOcwZEos3+jLD6dqXRnTK2dThsAAAAAAAAWABQsv3IFyzgo+UZzfU37WXRY7uf1d7gLAAAAAAAAFgAUp0xNEcGFE6y1shIJGPRq7BxIyIy4CwAAAAAAABYAFC8DGsxscZQ/pzBxEkbwNFeTtFM8irMkAAAAAAAiUSD67BwiZWl/Po4xIiGHEhzN1eRIX6wZE9filhqzrrte2E4bAAAAAAAAFgAUHNvVRO9avbmCXJgVVwMV1g0i0xboAwAAAAAAACJRIF43kymSsN0WG7dJPCyj/J64FcxVhS5pL5zrVMXmpS4DuAsAAAAAAAAWABSoSqJYvf0kKvt/FOjIAwH1+zAAU9AHAAAAAAAAIlEgQPULNXNOr097hvuBeDn3Lw6S4eXgilSkyAdnnV8ASznQBwAAAAAAACJRIFDWVp4cSnlRruveiA3kkgEyv9qAc9PQC2RH1eJHS/pK6AMAAAAAAAAWABS1RUJBOFW8oIlOhVt4WM0HvKh7gE4bAAAAAAAAFgAUVx2qRlEpZ596y7+gf0gQl4D7Ux3gLgAAAAAAABYAFOgAaz2XcG/ERcsvrNKfHarIMKyElg8AAAAAAAAWABQscbNNf4epNqAWLcMp9F1yACJ8qaAPAAAAAAAAIlEgBSsAiEmG2fNtu3MkVqiseMjJt5lQs6RCitpTi33vSONOGwAAAAAAABYAFPK6oluBIv4seo/AsvSaJ/oMNDsMcBcAAAAAAAAWABTpSn6EJzKNZc3IoF0Ifw1i/02/jugDAAAAAAAAFgAU8Nu7doN2IMRyFe2oAywt6k3Sejq4CwAAAAAAABYAFPnZdFMnYOhpJ/5nbYPK3dv4ajwIuAsAAAAAAAAWABRjLpAhPq0BYYrJ1vjWP8jfcaj+SrgLAAAAAAAAFgAULKf4gsgPttO80N/dvVDLa9uyc8W4CwAAAAAAABYAFLOawkSKkzmCwOYPxmWZGciBpt0IThsAAAAAAAAWABS9MSBXSC41DwcBB2LWYVJbHdkW+7gLAAAAAAAAFgAUmp4nMiXmaCFTYxDdWLBtERj84ru4CwAAAAAAABYAFJmEuC9aP5AHizXs+ESoWQQ3TD2LuAsAAAAAAAAWABSe1ZRfXz/BpA9pEd8Ig8GWa57LfrgLAAAAAAAAFgAUThXcLKxLByVaJIH+CD6Mtx2EuAO4CwAAAAAAABYAFIphWqa7KNfP9yQFGv5UE/XXFiXbuAsAAAAAAAAWABT4taAOIkhQ/p2x7/c8RB1PBFVJbdAHAAAAAAAAFgAUDNJn8nX2FDN9lRaNNI6eItDf6cXoAwAAAAAAACJRIPxIqkOLqd90nyUZb9gOl9MMRxSQNfS0PHesX5TPfPr3cBcAAAAAAAAiUSAeyArV0BXs9YzrFHUypGQQ85vwhA+ni4+W7y+xtQntDdAHAAAAAAAAIlEgEfM800bsFJzTmZYwpN37cXlw63vmB/s1di9K5AyF3GlwFwAAAAAAABYAFGEtSxhvR3rGOOYnAnYuPeJ6kNEduAsAAAAAAAAWABQY05CynqPwd0xiLEnddHtuOmd2crgLAAAAAAAAFgAUp0Lc/989r5oJuROrAaEXPCerdYO4CwAAAAAAABYAFODWIy/YPzMN/aydkyUoWIW8bbrmThsAAAAAAAAWABTv0S2FWp3/Qyi3txq7jlGLGI7tRbgLAAAAAAAAFgAUagidCO+nR4OkjrsSAxBh4DGFnvy4CwAAAAAAABYAFFK+NdKv5UjVOJAuicj2YPjodw81cBcAAAAAAAAWABQAbyMRF1N7YZ1qLqSvUPq7CxJxUbgLAAAAAAAAFgAUNbDKz2yHOuRPcZ9UF7gIPStbJC3oAwAAAAAAABYAFFYhdmS2wtgLXzqAzt/bFRDS3/OQpjYAAAAAAAAWABQtMGeoWqOpHgQUl5v4u35sXNej5ugDAAAAAAAAFgAUk1vkka8Ch7uxMJIzhCNS4xATFBzQBwAAAAAAABYAFGjGNREV3Ro27dvwhRFTrxYBT082ThsAAAAAAAAWABRKO+3WSpkoNIQJgYt8TLvwleM65U4bAAAAAAAAFgAUqEL8a9E+DN8g2CsNioVQGESDVhi4CwAAAAAAABYAFDwpNbIjOC+LuKVIaU0lKd7PZ7tOuAsAAAAAAAAWABTotF8awwjhYZv6ld/lrePUO/arNLgLAAAAAAAAFgAUIVlbsicjUYc+GK6QIRPkl637e/TQBwAAAAAAACJRIJOlx+r0brWX9LgNPOC3kx03qSXMF5Na3ZFIEm7jrYF8ThsAAAAAAAAWABQJIUoPTt7geI5eIiAHOyJ13SuIyegDAAAAAAAAFgAUobLK/Fpn/TV3zsB5oj7y+FzUZTy4CwAAAAAAABYAFKlPJbTMjemGOn47Ye9xUpNvCIWsuAsAAAAAAAAWABRwNWEOW/9mvhemA6KRb1lUA8o9x7gLAAAAAAAAFgAUynOwBbBmtNLGH1qcp0JpF8XXB9cCRzBEAiB9vbguiayyJ2DMSMMapPV2oezh0L0kQFTCyVvW5+0N1wIgUh515mEWKNpoStth7zoRBqC1LZ+WLQhMBtuKY8nHANgBIQIKrChpW3DO5pwI1bjLVDX1SjSlYmWKx5zXpcdavMBIhdJoJwABAR/oAwAAAAAAABYAFLVFQkE4VbygiU6FW3hYzQe8qHuAIgYCRsGOp8ViS4fl9lpghCyaIrJ65+NjCpWr6zVFUll2GCQYmMfXdFQAAIABAACAAAAAgAAAAAAAAAAAAAEAvwIAAAAAAQFsGVY6XEFc+5KCE4jmpSnc4upA1Y6xDQf7w0qUNTqYdwAAAAAAAQAAAAHn5gAAAAAAABYAFMSNq3RDJdWnCCNQdacqD0+mxRZvAkcwRAIgadmTL9bf5NBYCZeOlQh1ZzCRe7EGs0YxQcxbUaK7cG8CIAycPHoyRY0OowG+Mp3xqd0M9j9yMkc/N/Nv3w7871tZASECRsGOp8ViS4fl9lpghCyaIrJ65+NjCpWr6zVFUll2GCQAAAAAAQEf5+YAAAAAAAAWABTEjat0QyXVpwgjUHWnKg9PpsUWbyIGAreJ4sB7Ik8fypffuBdhxBul3jHqGlUp/EcuZxLh7xVOGJjH13RUAACAAQAAgAAAAIAAAAAAAQAAAAAiAgJGwY6nxWJLh+X2WmCELJoisnrn42MKlavrNUVSWXYYJBiYx9d0VAAAgAEAAIAAAACAAAAAAAAAAAAAIgIC+q8/Jxb2rsWiT7FGlYyPL8OWpjSk718idglFUcSdpUAYmMfXdFQAAIABAACAAAAAgAAAAAACAAAAACICAreJ4sB7Ik8fypffuBdhxBul3jHqGlUp/EcuZxLh7xVOGJjH13RUAACAAQAAgAAAAIAAAAAAAQAAAAAiAgL6rz8nFvauxaJPsUaVjI8vw5amNKTvXyJ2CUVRxJ2lQBiYx9d0VAAAgAEAAIAAAACAAAAAAAIAAAAA';
      parsedPsbtOutput = Psbt.parse(psbtString).outputs[0];
    });
    group('publicKey', () {
      test('Get public key of bip32 derivation path', () {
        expect(parsedPsbtOutput.bip32Derivations.single.publicKey,
            "0246c18ea7c5624b87e5f65a60842c9a22b27ae7e3630a95abeb35455259761824");
      });
    });
    group('masterFingerprint', () {
      test('Get master fingerprint of bip32 derivation path', () {
        expect(parsedPsbtOutput.bip32Derivations.single.masterFingerprint,
            "98C7D774");
      });
    });
    group('path', () {
      test('Get derivation path', () {
        expect(
            parsedPsbtOutput.bip32Derivations.single.path, "m/84'/1'/0'/0/0");
      });
    });
  });
}

/// The same PSBT with every PSBT_GLOBAL_XPUB record removed.
///
/// Also drops the coconut identifier, so the result looks like a PSBT from a
/// wallet that never wrote either field.
Psbt _withoutGlobalXpubs(Psbt psbt) {
  final Map<String, dynamic> keyMap = psbt.toKeyMap();
  keyMap['global'].removeWhere((String key, dynamic _) =>
      key.startsWith('01') || key.startsWith('fc07636f636f6e757401'));
  return Psbt.parse(Psbt(keyMap).serialize());
}

/// The same PSBT with input 0's witness UTXO replaced by one paying [address].
///
/// Everything else, the derivation metadata included, is left alone.
Psbt _withForeignWitnessUtxo(Psbt psbt, String address) {
  final Map<String, dynamic> keyMap = psbt.toKeyMap();
  final int amount = psbt.inputs[0].witnessUtxo!.amount;
  keyMap['inputs'][0]['01'] =
      TransactionOutput.forPayment(amount, address).serialize();
  return Psbt.parse(Psbt(keyMap).serialize());
}

/// A P2WSH multisig PSBT: a finalized counterparty input, then our input.
Psbt _payjoinMultisigProposal(MultisignatureVault multisig) =>
    PayjoinFixture.build(multisig,
        inputs: [
          PayjoinFixture.foreignInput(PayjoinFixture.counterpartyVault(), 0),
          OwnedInput(PayjoinFixture.ownedUtxo(multisig, 0)),
        ],
        outputs: [
          OwnedOutput(150000, '${multisig.derivationPath}/0/3'),
          ForeignOutput(49000, UtxoFixture.receiveAddress),
        ],
        globalsFrom: multisig);

/// A Taproot PSBT: our input, then a finalized counterparty Taproot input.
Psbt _payjoinTaprootProposal(TaprootVault taproot) =>
    PayjoinFixture.build(taproot,
        inputs: [
          OwnedInput(PayjoinFixture.ownedUtxo(taproot, 0)),
          PayjoinFixture.foreignInput(
              PayjoinFixture.taprootCounterpartyVault(), 0),
        ],
        outputs: [
          OwnedOutput(150000, '${taproot.derivationPath}/0/3'),
          ForeignOutput(49000, UtxoFixture.receiveAddress),
        ],
        globalsFrom: taproot);

/// Builds the transaction from the PSBT's final witnesses alone and checks
/// every input against its witness UTXO.
bool _spendIsValid(Psbt psbt) {
  final Transaction tx =
      Transaction.parseUnsignedTransaction(psbt.toKeyMap()['global']['00']);
  for (int i = 0; i < psbt.inputs.length; i++) {
    tx.inputs[i].witnessList = psbt.inputs[i].finalScriptWitness!;
  }
  return tx
      .validateSpend(psbt.inputs.map((input) => input.witnessUtxo!).toList());
}

@Tags(['unit'])
library;

import 'package:coconut_lib/coconut_lib.dart';
import 'package:test/test.dart';

import '../../fixtures/test_fixtures.dart';

void main() {
  late SingleSignatureVault vault;
  setUp(() {
    vault = PayjoinFixture.ourVault();
  });

  group('payjoin fixtures', () {
    test('foreign inputs are finalized and carry no derivations', () {
      final Psbt psbt = PayjoinFixture.senderProposal();

      expect(psbt.inputs[1].isFinalized, isTrue);
      expect(psbt.inputs[1].witnessUtxo, isNotNull);
      expect(psbt.inputs[1].bip32Derivation, isNull);
      expect(psbt.inputs[0].isFinalized, isFalse);
      expect(psbt.inputs[2].isFinalized, isFalse);
    });

    test('final_script_sig marks an input finalized', () {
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

  group('addressType', () {
    test('skips a leading foreign input', () {
      expect(PayjoinFixture.receiverProposal().addressType, AddressType.p2wpkh);
    });

    // A fresh copy: toKeyMap returns the PSBT's own map.
    Map<String, dynamic> keyMapOf(Psbt psbt) =>
        Psbt.parse(psbt.serialize()).toKeyMap();
    Psbt rebuild(Map<String, dynamic> keyMap) =>
        Psbt.parse(Psbt.fromMap(keyMap).serialize());

    test('prefers an unfinalized input over a finalized one with derivations',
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

    test('falls back to a finalized input when every input is finalized', () {
      final Map<String, dynamic> keyMap =
          keyMapOf(PayjoinFixture.receiverProposal());
      keyMap['inputs'][2]['08'] = keyMap['inputs'][0]['08'];
      final Psbt psbt = rebuild(keyMap);

      expect(psbt.inputs.every((input) => input.isFinalized), isTrue);
      expect(psbt.addressType, AddressType.p2wpkh);
    });

    test('is null when no input carries derivations', () {
      final Map<String, dynamic> keyMap =
          keyMapOf(PayjoinFixture.receiverProposal());
      (keyMap['inputs'][2] as Map<String, String>)
          .removeWhere((key, _) => key.startsWith('06'));
      final Psbt psbt = rebuild(keyMap);

      expect(psbt.inputs[2].bip32Derivation, isNull);
      expect(psbt.addressType, isNull);
    });

    test('reads a Taproot input behind a foreign P2WPKH input', () {
      final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
      final Psbt psbt = PayjoinFixture.build(taproot,
          inputs: [
            PayjoinFixture.foreignInput(PayjoinFixture.counterpartyVault(), 0),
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

    test('throws when there are no inputs', () {
      final Psbt psbt = rebuild(keyMapOf(PayjoinFixture.receiverProposal()));
      psbt.inputs.clear();

      expect(() => psbt.addressType, throwsException);
    });
  });

  group('hasPublicKeyInPsbt', () {
    test('finds our key behind a leading foreign input', () {
      final String psbt = PayjoinFixture.receiverProposal().serialize();

      expect(vault.keyStore.hasPublicKeyInPsbt(psbt), isTrue);
      expect(vault.hasPublicKeyInPsbt(psbt), isTrue);
      expect(
          PayjoinFixture.counterpartyVault().keyStore.hasPublicKeyInPsbt(psbt),
          isFalse);
    });
  });

  group('validateSingleSignaturePolicy', () {
    test('rejects foreign inputs by default', () {
      for (final Psbt psbt in [
        PayjoinFixture.senderProposal(),
        PayjoinFixture.receiverProposal()
      ]) {
        expect(
            () => psbt.validateSingleSignaturePolicy(vault),
            throwsA(isA<PsbtException>()
                .having((e) => e.code, 'code', PsbtErrorCode.missingMetadata)));
      }
    });

    test('accepts finalized foreign inputs when allowed', () {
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

    test('accepts a finalized foreign Taproot input when allowed', () {
      final Psbt psbt = PayjoinFixture.senderProposal(
          foreignSigner: PayjoinFixture.taprootCounterpartyVault());

      expect(
          () => psbt.validateSingleSignaturePolicy(vault,
              allowFinalizedForeignInputs: true),
          returnsNormally);
    });

    test('still rejects an unfinalized input without derivations', () {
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

    test('checks a finalized input that claims our fingerprint', () {
      final Map<String, dynamic> keyMap =
          PayjoinFixture.senderProposal().toKeyMap();
      // A forged key under our fingerprint and path, on a finalized input.
      final String forgedKey = PayjoinFixture.counterpartyVault()
          .keyStore
          .getPublicKey(0, isChange: false);
      final String ourDerivation = (keyMap['inputs'][0] as Map<String, dynamic>)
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

    test('checks an owned input whose witness UTXO was swapped', () {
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

    test('requires at least one owned input', () {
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

  group('matchesVault', () {
    test('is false for foreign inputs by default and true when allowed', () {
      for (final Psbt psbt in [
        PayjoinFixture.senderProposal(),
        PayjoinFixture.receiverProposal()
      ]) {
        expect(psbt.matchesVault(vault), isFalse);
        expect(psbt.matchesVault(vault, allowFinalizedForeignInputs: true),
            isTrue);
      }
    });

    test('ignores the counterparty xpub and identifier when allowed', () {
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
      expect(
          psbt.matchesVault(vault, allowFinalizedForeignInputs: true), isTrue);
    });
  });

  group('addSignatureToPsbt', () {
    test('rejects foreign inputs by default', () {
      final String psbt = PayjoinFixture.senderProposal().serialize();

      expect(
          () => vault.addSignatureToPsbt(psbt), throwsA(isA<PsbtException>()));
      expect(() => vault.keyStore.addSignatureToPsbt(psbt, AddressType.p2wpkh),
          throwsA(isA<PsbtException>()));
    });

    test('validates but does not sign a finalized input that names our key',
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

      final Psbt signed = Psbt.parse(vault.addSignatureToPsbt(psbt.serialize(),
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
      test('signs only our inputs of the $name proposal', () {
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
  });

  group('isSigned', () {
    test('looks past a leading foreign input', () {
      final Psbt unsigned = PayjoinFixture.receiverProposal();
      final Psbt signed = Psbt.parse(vault.addSignatureToPsbt(
          unsigned.serialize(),
          allowFinalizedForeignInputs: true));

      expect(unsigned.isSigned(vault.keyStore), isFalse);
      expect(signed.isSigned(vault.keyStore), isTrue);
    });
  });

  group('finalizeInputs', () {
    late Psbt original;
    setUp(() {
      original = PayjoinFixture.build(vault, inputs: [
        OwnedInput(PayjoinFixture.ownedUtxo(vault, 0)),
        OwnedInput(PayjoinFixture.ownedUtxo(vault, 1)),
      ], outputs: [
        ForeignOutput(150000, PayjoinFixture.counterpartyVault().getAddress(5)),
        OwnedOutput(49000, '${vault.derivationPath}/1/1'),
      ]);
    });

    Psbt sign(Psbt psbt) =>
        Psbt.parse(vault.addSignatureToPsbt(psbt.serialize(),
            allowFinalizedForeignInputs: true));

    test('writes P2WPKH witnesses and clears signing data', () {
      final Psbt signed = sign(original);
      final List<Signature> signatures =
          signed.inputs.map((input) => input.partialSig!.single).toList();

      final Psbt finalized = Psbt.parse(signed.finalizeInputs().serialize());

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

    test('keeps derivations on request', () {
      final Psbt finalized = Psbt.parse(
          sign(original).finalizeInputs(keepDerivations: true).serialize());

      for (final PsbtInput input in finalized.inputs) {
        expect(input.isFinalized, isTrue);
        expect(input.partialSig, isEmpty);
        expect(input.bip32Derivation, hasLength(1));
      }
      expect(finalized.matchesVault(vault), isTrue);
    });

    test('leaves foreign inputs untouched', () {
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

    test('fails without changing the PSBT when an input is unsigned', () {
      final Psbt partlySigned = sign(original);
      (partlySigned.toKeyMap()['inputs'][1] as Map<String, dynamic>)
          .removeWhere((key, _) => key.startsWith('02'));
      final Psbt psbt =
          Psbt.parse(Psbt.fromMap(partlySigned.toKeyMap()).serialize());
      final String before = psbt.serialize();

      expect(
          () => psbt.finalizeInputs(),
          throwsA(isA<PsbtException>()
              .having(
                  (e) => e.code, 'code', PsbtErrorCode.insufficientSignatures)
              .having((e) => e.inputIndex, 'inputIndex', 1)));
      expect(psbt.serialize(), before);
    });

    test('rejects an invalid signature', () {
      final Psbt signed = sign(original);
      final Map<String, dynamic> input0 = signed.toKeyMap()['inputs'][0];
      final Map<String, dynamic> input1 = signed.toKeyMap()['inputs'][1];
      final String key0 = input0.keys.firstWhere((k) => k.startsWith('02'));
      final String key1 = input1.keys.firstWhere((k) => k.startsWith('02'));
      // Input 1's signature under input 0's key: well-formed, wrong digest.
      input0[key0] = input1[key1];
      final Psbt psbt = Psbt.parse(Psbt.fromMap(signed.toKeyMap()).serialize());

      expect(
          () => psbt.finalizeInputs(),
          throwsA(isA<PsbtException>()
              .having((e) => e.code, 'code', PsbtErrorCode.invalidSignature)
              .having((e) => e.inputIndex, 'inputIndex', 0)));
    });

    test('writes P2WSH multisig witnesses in script key order', () {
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

      final Psbt finalized = Psbt.parse(signed.finalizeInputs().serialize());

      expect(finalized.inputs[1].finalScriptWitness, [
        '00',
        ...expectedSignatures,
        witnessScript.rawSerialize(),
      ]);
      expect(finalized.inputs[1].witnessScript, isNull);
      expect(finalized.toKeyMap()['inputs'][0], psbt.toKeyMap()['inputs'][0]);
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

    test('rejects a multisig input short of signatures', () {
      final MultisignatureVault multisig = WalletFixture.p2wshVault();
      final Map<String, dynamic> keyMap = signedMultisig(multisig).toKeyMap();
      final Map<String, dynamic> input = keyMap['inputs'][1];
      expect(input.keys.where((key) => key.startsWith('02')), hasLength(2));
      input.remove(input.keys.firstWhere((key) => key.startsWith('02')));
      final Psbt psbt = reparse(keyMap);
      final String before = psbt.serialize();

      expect(() => psbt.finalizeInputs(),
          failsWith(PsbtErrorCode.insufficientSignatures, 1));
      expect(psbt.serialize(), before);
    });

    test('rejects an invalid multisig signature', () {
      final MultisignatureVault multisig = WalletFixture.p2wshVault();
      final Map<String, dynamic> keyMap = signedMultisig(multisig).toKeyMap();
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

    test('rejects a multisig input without its witness script', () {
      final MultisignatureVault multisig = WalletFixture.p2wshVault();
      final Map<String, dynamic> keyMap = signedMultisig(multisig).toKeyMap();
      (keyMap['inputs'][1] as Map<String, dynamic>).remove('05');
      final Psbt psbt = reparse(keyMap);

      expect(() => psbt.finalizeInputs(),
          failsWith(PsbtErrorCode.missingMetadata, 1));
    });

    test('rejects a witness UTXO that does not commit to the witness script',
        () {
      final MultisignatureVault multisig = WalletFixture.p2wshVault();
      final Psbt signed = signedMultisig(multisig);
      final Map<String, dynamic> keyMap = signed.toKeyMap();
      final String amount = Codec.encodeHex(Converter.intToLittleEndianBytes(
          signed.inputs[1].witnessUtxo!.amount, 8));
      keyMap['inputs'][1]['01'] =
          TransactionOutput.parse('${amount}220020${'ab' * 32}').serialize();
      final Psbt psbt = reparse(keyMap);

      expect(() => psbt.finalizeInputs(),
          failsWith(PsbtErrorCode.utxoMismatch, 1));
    });

    test('rejects an input without its witness UTXO', () {
      final Map<String, dynamic> keyMap = sign(original).toKeyMap();
      (keyMap['inputs'][0] as Map<String, dynamic>).remove('01');
      final Psbt psbt = reparse(keyMap);

      expect(() => psbt.finalizeInputs(),
          failsWith(PsbtErrorCode.missingMetadata, 0));
    });

    test('rejects a signature that is not SIGHASH_ALL', () {
      final Map<String, dynamic> keyMap = sign(original).toKeyMap();
      final Map<String, dynamic> input = keyMap['inputs'][0];
      final String key = input.keys.firstWhere((key) => key.startsWith('02'));
      final String signature = input[key];
      // Same signature, sighash byte changed: ALL (01) to NONE (02).
      input[key] = '${signature.substring(0, signature.length - 2)}02';
      final Psbt psbt = reparse(keyMap);

      expect(() => psbt.finalizeInputs(),
          failsWith(PsbtErrorCode.invalidSignature, 0));
    });

    test('rejects an input signed by another key', () {
      final Map<String, dynamic> keyMap = sign(original).toKeyMap();
      final Map<String, dynamic> input = keyMap['inputs'][0];
      final String key = input.keys.firstWhere((key) => key.startsWith('02'));
      final String otherKey = PayjoinFixture.counterpartyVault()
          .keyStore
          .getPublicKey(0, isChange: false);
      input['02$otherKey'] = input.remove(key);
      final Psbt psbt = reparse(keyMap);

      expect(() => psbt.finalizeInputs(),
          failsWith(PsbtErrorCode.insufficientSignatures, 0));
    });

    test('does not finalize an input that is neither P2WPKH nor P2WSH', () {
      final Map<String, dynamic> keyMap = sign(original).toKeyMap();
      final String amount = Codec.encodeHex(Converter.intToLittleEndianBytes(
          original.inputs[0].witnessUtxo!.amount, 8));
      keyMap['inputs'][0]['01'] =
          TransactionOutput.parse('${amount}1976a914${'11' * 20}88ac')
              .serialize();
      final Psbt psbt = reparse(keyMap);

      expect(() => psbt.finalizeInputs(), throwsUnsupportedError);
    });

    test('finalizing twice changes nothing the second time', () {
      final String once = sign(original).finalizeInputs().serialize();

      expect(Psbt.parse(once).finalizeInputs().serialize(), once);
    });

    test('does not finalize Taproot inputs', () {
      final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
      final Psbt signed = Psbt.parse(taproot
          .addSignatureToPsbt(PsbtFixture.p2trKeyPathUnsigned().serialize()));

      expect(() => signed.finalizeInputs(), throwsUnsupportedError);
    });
  });

  group('netAmount', () {
    test('is our outputs minus our inputs', () {
      // Sender: spends 2 x 100000, keeps 149000 in change.
      expect(PayjoinFixture.senderProposal().netAmount(vault), -51000);
      // Receiver: spends 100000, receives 200000.
      expect(PayjoinFixture.receiverProposal().netAmount(vault), 100000);
    });

    test('ignores the amount a foreign input claims', () {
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

    test('counts addresses the caller recognises', () {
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
      expect(stripped.netAmount(vault, isOwnedAddress: known.contains), -50000);
    });

    test('fails clearly when our input lacks its witness UTXO', () {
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

  group('fee', () {
    test('counts every input amount', () {
      expect(PayjoinFixture.senderProposal().fee, 1000);
    });

    test('fails clearly without every witness UTXO', () {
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

  group('getSignedTransaction', () {
    Psbt signedProposal({WalletBase? foreignSigner}) =>
        Psbt.parse(vault.addSignatureToPsbt(
            PayjoinFixture.senderProposal(foreignSigner: foreignSigner)
                .serialize(),
            allowFinalizedForeignInputs: true));

    void expectValidExtraction(Psbt psbt, AddressType addressType) {
      final Transaction tx = psbt.getSignedTransaction(addressType);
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

    test('extracts our inputs beside a foreign P2WPKH input', () {
      expectValidExtraction(signedProposal(), AddressType.p2wpkh);
      expectValidExtraction(
          signedProposal().finalizeInputs(), AddressType.p2wpkh);
    });

    test('extracts our inputs beside a foreign Taproot key-path input', () {
      final Psbt psbt = signedProposal(
          foreignSigner: PayjoinFixture.taprootCounterpartyVault());

      expectValidExtraction(psbt, AddressType.p2wpkh);
      expectValidExtraction(psbt.finalizeInputs(), AddressType.p2wpkh);
    });

    test('rejects an invalid foreign Taproot witness', () {
      final Psbt psbt = signedProposal(
          foreignSigner: PayjoinFixture.taprootCounterpartyVault());
      final String signature = psbt.inputs[1].finalScriptWitness!.single;
      // Change the last byte of the Schnorr signature.
      final String forged = signature.substring(0, signature.length - 2) +
          (signature.endsWith('00') ? '01' : '00');
      psbt.toKeyMap()['inputs'][1]['08'] =
          PayjoinFixture.serializeWitness([forged]);

      expect(
          () => Psbt.fromMap(psbt.toKeyMap())
              .getSignedTransaction(AddressType.p2wpkh),
          throwsA(isA<PsbtException>()
              .having((e) => e.code, 'code', PsbtErrorCode.invalidSignature)
              .having((e) => e.inputIndex, 'inputIndex', 1)));
    });

    test('copies a foreign single-key P2WSH witness it cannot verify', () {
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
          .getSignedTransaction(AddressType.p2wpkh);

      expect(tx.inputs[1].witnessList, [signature, witnessScript]);
    });

    test('still rejects an invalid foreign P2WPKH witness', () {
      final Psbt psbt = signedProposal();
      final List<String> witness = psbt.inputs[1].finalScriptWitness!;
      final String signature = witness.first;
      // Change a byte inside r, keeping the DER encoding.
      final String forged = signature.replaceRange(
          20, 22, signature.substring(20, 22) == '00' ? '01' : '00');
      psbt.toKeyMap()['inputs'][1]['08'] =
          PayjoinFixture.serializeWitness([forged, witness.last]);

      expect(
          () => Psbt.fromMap(psbt.toKeyMap())
              .getSignedTransaction(AddressType.p2wpkh),
          throwsA(isA<PsbtException>()
              .having((e) => e.code, 'code', PsbtErrorCode.invalidSignature)
              .having((e) => e.inputIndex, 'inputIndex', 1)));
    });

    test('copies a foreign P2WPKH witness signed with another sighash', () {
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
          .getSignedTransaction(AddressType.p2wpkh);

      expect(tx.inputs[1].witnessList, [signature, witness.last]);
    });

    test('copies a foreign multisig P2WSH witness signed with another sighash',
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

      final Transaction tx = proposal.getSignedTransaction(AddressType.p2wpkh);

      expect(tx.inputs[1].witnessList, proposal.inputs[1].finalScriptWitness);
      expect(tx.inputs[1].witnessList.skip(1), [signature, witnessScript]);
    });

    test('copies a foreign Taproot signature with another sighash', () {
      final Psbt psbt = signedProposal(
          foreignSigner: PayjoinFixture.taprootCounterpartyVault());
      final Map<String, dynamic> keyMap = psbt.toKeyMap();
      final String signature =
          '${psbt.inputs[1].finalScriptWitness!.single.substring(0, 128)}83';
      keyMap['inputs'][1]['08'] = PayjoinFixture.serializeWitness([signature]);

      final Transaction tx = Psbt.parse(Psbt.fromMap(keyMap).serialize())
          .getSignedTransaction(AddressType.p2wpkh);

      expect(tx.inputs[1].witnessList, [signature]);
    });

    test('writes a foreign final scriptSig', () {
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
          .getSignedTransaction(AddressType.p2wpkh);

      expect(tx.inputs[1].scriptSig.rawSerialize(), '16$redeemScript');
      expect(tx.inputs[1].witnessList, psbt.inputs[1].finalScriptWitness);
      // Serialized as length 0x17, then the push of the redeem script.
      expect(tx.serialize(), contains('1716$redeemScript'));
    });

    test('extracts a multisig vault spend beside a foreign input', () {
      final MultisignatureVault multisig = WalletFixture.p2wshVault();
      final Psbt psbt = Psbt.parse(multisig.addSignatureToPsbt(
          PayjoinFixture.build(multisig, inputs: [
            PayjoinFixture.foreignInput(PayjoinFixture.counterpartyVault(), 0),
            OwnedInput(PayjoinFixture.ownedUtxo(multisig, 0)),
          ], outputs: [
            OwnedOutput(150000, '${multisig.derivationPath}/0/3'),
            ForeignOutput(49000, UtxoFixture.receiveAddress),
          ]).serialize(),
          allowFinalizedForeignInputs: true));

      expectValidExtraction(psbt, AddressType.p2wsh);
      expectValidExtraction(psbt.finalizeInputs(), AddressType.p2wsh);
    });

    test('extracts a Taproot vault spend beside foreign inputs', () {
      final TaprootVault taproot = WalletFixture.p2trKeyPathVault();
      final Psbt psbt = Psbt.parse(taproot.addSignatureToPsbt(
          PayjoinFixture.build(taproot, inputs: [
            OwnedInput(PayjoinFixture.ownedUtxo(taproot, 0)),
            PayjoinFixture.foreignInput(
                PayjoinFixture.taprootCounterpartyVault(), 0),
            PayjoinFixture.foreignInput(PayjoinFixture.counterpartyVault(), 0),
          ], outputs: [
            OwnedOutput(250000, '${taproot.derivationPath}/0/3'),
            ForeignOutput(49000, UtxoFixture.receiveAddress),
          ]).serialize(),
          allowFinalizedForeignInputs: true));

      expectValidExtraction(psbt, AddressType.p2tr);
    });
  });

  group('payjoin round trip', () {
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

    test('signs, finalizes and extracts the sender side', () {
      // The Original is a broadcastable fallback on its own.
      final Transaction fallback =
          original.getSignedTransaction(vault.addressType);
      expect(
          fallback.validateSpend(
              original.inputs.map((input) => input.witnessUtxo!).toList()),
          isTrue);

      final Psbt proposal = PayjoinFixture.receiverContribution(
          original, receiverInput,
          inputIndex: 1, outputIndex: 0, receiverFee: 300);
      expect(proposal.matchesVault(vault), isFalse);
      expect(proposal.matchesVault(vault, allowFinalizedForeignInputs: true),
          isTrue);
      expect(proposal.netAmount(vault), original.netAmount(vault));
      expect(proposal.unsignedTransaction!.outputs[0].amount,
          150000 + 70000 - 300);

      final Psbt signed = Psbt.parse(vault.addSignatureToPsbt(
          proposal.serialize(),
          allowFinalizedForeignInputs: true));
      final Psbt finalized = Psbt.parse(signed.finalizeInputs().serialize());
      final Transaction payjoin =
          finalized.getSignedTransaction(vault.addressType);

      expect(payjoin.inputs, hasLength(3));
      expect(
          payjoin.inputs[1].witnessList, proposal.inputs[1].finalScriptWitness);
      expect(
          payjoin.validateSpend(
              finalized.inputs.map((input) => input.witnessUtxo!).toList()),
          isTrue);
      expect(_spendIsValid(finalized), isTrue);
    });

    test('needs the derivations kept on the Original', () {
      final Psbt strictOriginal = Psbt.parse(Psbt.parse(
              vault.addSignatureToPsbt(Psbt.fromTransaction(
                      Transaction.forSinglePayment([
                        PayjoinFixture.ownedUtxo(vault, 0),
                        PayjoinFixture.ownedUtxo(vault, 1)
                      ], PayjoinFixture.counterpartyVault().getAddress(5),
                          '${vault.derivationPath}/1/1', 150000, 2, vault),
                      vault)
                  .serialize()))
          .finalizeInputs()
          .serialize());

      final Psbt proposal = PayjoinFixture.receiverContribution(
          strictOriginal, receiverInput,
          inputIndex: 1, outputIndex: 0);

      expect(proposal.matchesVault(vault, allowFinalizedForeignInputs: true),
          isFalse);
    });
  });

  group('multisignature vault', () {
    late MultisignatureVault multisig;
    late Psbt psbt;
    setUp(() {
      multisig = WalletFixture.p2wshVault();
      psbt = PayjoinFixture.build(multisig,
          inputs: [
            PayjoinFixture.foreignInput(PayjoinFixture.counterpartyVault(), 0),
            OwnedInput(PayjoinFixture.ownedUtxo(multisig, 0)),
          ],
          outputs: [
            OwnedOutput(150000, '${multisig.derivationPath}/0/3'),
            ForeignOutput(49000, UtxoFixture.receiveAddress),
          ],
          globalsFrom: multisig);
    });

    test('accepts finalized foreign inputs only when allowed', () {
      expect(psbt.matchesVault(multisig), isFalse);
      expect(psbt.matchesVault(multisig, allowFinalizedForeignInputs: true),
          isTrue);
    });

    test('checks a finalized input that claims our fingerprint', () {
      final Map<String, dynamic> keyMap = psbt.toKeyMap();
      final String forgedKey = PayjoinFixture.counterpartyVault()
          .keyStore
          .getPublicKey(0, isChange: false);
      final String ourDerivation = (keyMap['inputs'][1] as Map<String, dynamic>)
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
      expect(forged.matchesVault(multisig, allowFinalizedForeignInputs: true),
          isFalse);
    });

    test('requires at least one owned input', () {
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
          foreignOnly.matchesVault(multisig, allowFinalizedForeignInputs: true),
          isFalse);
    });

    test('ignores the global xpubs when allowed', () {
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

    test('signs only our inputs', () {
      expect(() => multisig.addSignatureToPsbt(psbt.serialize()),
          throwsA(isA<PsbtException>()));

      final Psbt signed = Psbt.parse(multisig.addSignatureToPsbt(
          psbt.serialize(),
          allowFinalizedForeignInputs: true));

      expect(signed.inputs[0].partialSig, isEmpty);
      expect(signed.inputs[1].partialSig, hasLength(2));
    });
  });

  group('taproot vault', () {
    late TaprootVault taproot;
    late Psbt psbt;
    setUp(() {
      taproot = WalletFixture.p2trKeyPathVault();
      psbt = PayjoinFixture.build(taproot,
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
    });

    test('accepts finalized foreign inputs only when allowed', () {
      expect(psbt.matchesVault(taproot), isFalse);
      expect(psbt.matchesVault(taproot, allowFinalizedForeignInputs: true),
          isTrue);
    });

    test('checks a finalized input that claims our fingerprint', () {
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

    test('requires at least one owned input', () {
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
          foreignOnly.matchesVault(taproot, allowFinalizedForeignInputs: true),
          isFalse);
    });

    test('ignores the global xpubs when allowed', () {
      // Only our input, but the PSBT carries another wallet's global xpub.
      final Psbt otherGlobals = PayjoinFixture.build(taproot,
          inputs: [OwnedInput(PayjoinFixture.ownedUtxo(taproot, 0))],
          outputs: [OwnedOutput(150000, '${taproot.derivationPath}/0/3')],
          globalsFrom: PayjoinFixture.taprootCounterpartyVault());

      expect(otherGlobals.matchesVault(taproot), isFalse);
      expect(
          otherGlobals.matchesVault(taproot, allowFinalizedForeignInputs: true),
          isTrue);
    });

    test('requires the witness UTXO of a foreign input', () {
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

    test('signs only our key-path inputs', () {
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

    test('extracts beside a foreign single-key P2WSH input', () {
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

      final Transaction tx = signed.getSignedTransaction(AddressType.p2tr);

      expect(tx.inputs[1].witnessList, [signature, witnessScript]);
    });

    test('extracts beside a foreign signature with another sighash', () {
      final Psbt signed = Psbt.parse(taproot.addSignatureToPsbt(
          psbt.serialize(),
          allowFinalizedForeignInputs: true));
      final Map<String, dynamic> keyMap = signed.toKeyMap();
      final String signature =
          '${signed.inputs[1].finalScriptWitness!.single.substring(0, 128)}83';
      keyMap['inputs'][1]['08'] = PayjoinFixture.serializeWitness([signature]);

      final Transaction tx = Psbt.parse(Psbt.fromMap(keyMap).serialize())
          .getSignedTransaction(AddressType.p2tr);

      expect(tx.inputs[1].witnessList, [signature]);
    });
  });
}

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

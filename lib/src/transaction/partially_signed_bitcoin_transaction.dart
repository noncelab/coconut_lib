part of '../../coconut_lib.dart';

/// Partially Signed Bitcoin Transaction used across signing boundaries.
///
/// [Psbt.fromTransaction] binds an unsigned transaction to wallet derivation
/// and prevout metadata. Before signing an imported PSBT, confirm
/// [matchesVault], inspect its recipients and fee, and validate signatures
/// during finalization.
///
/// {@category PSBT}
class Psbt {
  /// @nodoc
  static Map<int, String> globalKeyType = {
    0: 'UNSIGNED_TX',
    1: 'XPUB',
    2: 'TX_VERSION',
    3: 'LOCKTIME',
    4: 'TX_IN_COUNT',
    5: 'TX_OUT_COUNT',
    6: 'TX_MODIFIABLE',
    251: 'VERSION',
    252: 'PROPRIETARY'
  };

  /// @nodoc
  static Map<int, String> inputKeyType = {
    0: 'NON_WITNESS_UTXO',
    1: 'WITNESS_UTXO',
    2: 'PARTIAL_SIG',
    3: 'SIGHASH_TYPE',
    4: 'REDEEM_SCRIPT',
    5: 'WITNESS_SCRIPT',
    6: 'BIP32_DERIVATION',
    7: 'FINAL_SCRIPTSIG',
    8: 'FINAL_SCRIPTWITNESS',
    9: 'POR_COMMITMENT',
    10: 'RIPEMD160',
    11: 'SHA256',
    12: 'HASH160',
    13: 'HASH256',
    14: 'PREVIOUS_TXID',
    15: 'OUTPUT_INDEX',
    16: 'SEQUENCE',
    17: 'REQUIRED_TIME_LOCKTIME',
    18: 'REQUIRED_HEIGHT_LOCKTIME',
    19: 'TAP_KEY_SIG',
    20: 'TAP_SCRIPT_SIG',
    21: 'TAP_LEAF_SCRIPT',
    22: 'TAP_BIP32_DERIVATION',
    23: 'TAP_INTERNAL_KEY',
    24: 'TAP_MERKLE_ROOT',
    26: 'MUSIG2_PARTICIPANT_PUBKEY',
    27: 'MUSIG2_PUB_NONCE',
    28: 'MUSIG2_PARTIAL_SIG',
    252: 'PROPRIETARY'
  };

  /// @nodoc
  static Map<int, String> outputKeyType = {
    0: 'REDEEM_SCRIPT',
    1: 'WITNESS_SCRIPT',
    2: 'BIP32_DERIVATION',
    3: 'AMOUNT',
    4: 'SCRIPT',
    5: 'TAP_INTERNAL_KEY',
    6: 'TAP_TREE',
    7: 'TAP_BIP32_DERIVATION',
    8: 'MUSIG2_PARTICIPANT_PUBKEYS',
    252: 'PROPRIETARY'
  };

  /// @nodoc
  Map<String, dynamic> psbtMap;

  /// Get transaction not signed yet.
  Transaction? unsignedTransaction;

  /// @nodoc
  List<DerivationPath> globalExtendedPublicKeyList = [];

  /// @nodoc
  List<PsbtInput> inputs = [];

  /// @nodoc
  List<PsbtOutput> outputs = [];

  /// @nodoc
  List<DerivationPath> extendedPublicKeyList = [];

  /// @nodoc
  bool isFromCoconut = false;

  /// @nodoc
  String? identifier;

  /// Get the fee of the transaction.
  ///
  /// The fee is computed from every input's witness UTXO, including inputs
  /// another party contributed. Their amounts are unverified for SegWit v0
  /// inputs, so show [netAmount] to the user for a payjoin.
  int get fee => () {
        int totalInput = 0;
        int totalOutput = 0;
        if (inputs.isEmpty) {
          throw Exception('Inputs are empty');
        }
        for (int i = 0; i < inputs.length; i++) {
          final TransactionOutput? witnessUtxo = inputs[i].witnessUtxo;
          if (witnessUtxo == null) {
            throw PsbtException(PsbtErrorCode.missingMetadata,
                'Input is missing its witness UTXO.',
                inputIndex: i);
          }
          totalInput += witnessUtxo.amount;
        }
        for (int i = 0; i < unsignedTransaction!.outputs.length; i++) {
          totalOutput += unsignedTransaction!.outputs[i].amount;
        }
        return totalInput - totalOutput;
      }();

  /// The change in [wallet]'s balance if this transaction confirms: the
  /// outputs paying [wallet] minus the inputs it spends. Positive means
  /// incoming.
  ///
  /// An input or output belongs to [wallet] when its derivation metadata
  /// derives its address from [wallet], or when [isOwnedAddress] recognises
  /// the address. Pass [isOwnedAddress] when the PSBT may lack derivations,
  /// for example a payjoin proposal whose counterparty removed them.
  ///
  /// Throws a [PsbtException] when an input of [wallet] has no witness UTXO.
  int netAmount(WalletBase wallet,
      {bool Function(String address)? isOwnedAddress}) {
    // A SegWit v0 signature commits to the amount of the input it signs
    // (BIP 143) but not to other inputs' amounts. A counterparty's witness
    // UTXO can therefore misstate its amount, and any fee computed from it is
    // then wrong. The net amount reads only the wallet's own inputs, whose
    // amounts its signatures commit to, and the outputs, which SIGHASH_ALL
    // commits to.
    bool isOwned(String? address, Iterable<DerivationPath> derivations) =>
        address != null &&
        (PsbtOutput._derivesAddress(wallet,
                derivations.map((derivation) => derivation.path), address) ||
            (isOwnedAddress?.call(address) ?? false));

    int net = 0;
    for (final PsbtOutput output in outputs) {
      if (isOwned(_addressOrNull(output.outScript),
          [...output.bip32Derivations, ...output.tapBip32Derivations])) {
        net += output.outAmount!;
      }
    }
    for (int inputIndex = 0; inputIndex < inputs.length; inputIndex++) {
      final PsbtInput input = inputs[inputIndex];
      final List<DerivationPath> derivations = [
        ...?input.bip32Derivation,
        ...?input.tapBip32Derivation
      ];
      final TransactionOutput? witnessUtxo = input.witnessUtxo;
      if (witnessUtxo == null) {
        if (PsbtOutput._hasWalletPath(
            wallet, derivations.map((derivation) => derivation.path))) {
          throw PsbtException(PsbtErrorCode.missingMetadata,
              'Input is missing its witness UTXO.',
              inputIndex: inputIndex);
        }
        continue;
      }
      if (isOwned(_addressOrNull(witnessUtxo.scriptPubKey), derivations)) {
        net -= witnessUtxo.amount;
      }
    }
    return net;
  }

  static String? _addressOrNull(ScriptPublicKey? script) {
    if (script == null) {
      return null;
    }
    try {
      return script.getAddress();
    } catch (_) {
      return null;
    }
  }

  /// Get the sending amount, excluding change verified against [wallet].
  int sendingAmount(WalletBase wallet) {
    int sendingAmount = 0;
    for (PsbtOutput output in outputs) {
      if (output.isChange(wallet)) continue;
      sendingAmount += output.outAmount!;
    }

    return sendingAmount;
  }

  /// Infers the common address type from the derivation data of the first
  /// input that carries any, preferring inputs that are not finalized yet.
  ///
  /// Inputs another signer already finalized, such as a payjoin
  /// counterparty's, usually carry no derivations and may be of another
  /// type, so they do not decide the type of the inputs still to be signed.
  ///
  /// Returns `null` when no input contains a supported derivation map.
  AddressType? get addressType {
    if (inputs.isEmpty) {
      throw Exception('Inputs are empty');
    }
    AddressType? finalizedInputType;
    for (final PsbtInput input in inputs) {
      final AddressType? inputType = _derivationAddressType(input);
      if (inputType == null) {
        continue;
      }
      if (!input.isFinalized) {
        return inputType;
      }
      finalizedInputType ??= inputType;
    }
    return finalizedInputType;
  }

  static AddressType? _derivationAddressType(PsbtInput input) {
    if (input.bip32Derivation != null) {
      return input.witnessScript == null
          ? AddressType.p2wpkh
          : AddressType.p2wsh;
    }
    if (input.tapBip32Derivation != null) {
      return AddressType.p2tr;
    }
    return null;
  }

  /// Returns whether this PSBT's identifying metadata matches [wallet].
  ///
  /// Multisignature inputs are also checked against the complete vault policy.
  ///
  /// Set [allowFinalizedForeignInputs] to accept inputs another party has
  /// already finalized, as in a payjoin (BIP 78, BIP 77); see
  /// [validateSingleSignaturePolicy]. Global xpubs and the wallet identifier
  /// are then ignored because the PSBT may carry the other party's, and
  /// ownership rests on the per-input checks, as it does for PSBTs without
  /// global xpubs.
  bool matchesVault(WalletBase wallet,
      {bool allowFinalizedForeignInputs = false}) {
    final bool checkGlobals = !allowFinalizedForeignInputs;
    if (wallet is SingleSignatureVault) {
      // PSBT_GLOBAL_XPUB is optional, and wallets such as BlueWallet omit it.
      // Without it, ownership rests on the per-input BIP32_DERIVATION checks
      // in validateSingleSignaturePolicy below.
      if (checkGlobals && globalExtendedPublicKeyList.isNotEmpty) {
        if (globalExtendedPublicKeyList.length != 1) {
          return false;
        }
        KeyStore keyStore = wallet.keyStore;
        if (keyStore.extendedPublicKey.serializeForPsbt(toXpub: true) !=
            globalExtendedPublicKeyList.first.publicKey) {
          return false;
        }
        if (globalExtendedPublicKeyList.first.masterFingerprint !=
            keyStore.masterFingerprint) {
          return false;
        }
        if (globalExtendedPublicKeyList.first.path != wallet.derivationPath) {
          return false;
        }
      }
      if (checkGlobals &&
          isFromCoconut == true &&
          (identifier != Codec.encodeHex(Hash.sha256(wallet.descriptor)))) {
        return false;
      }
      try {
        validateSingleSignaturePolicy(wallet,
            allowFinalizedForeignInputs: allowFinalizedForeignInputs);
        return true;
      } on PsbtException {
        return false;
      }
    } else if (wallet is MultisignatureVault) {
      // PSBT_GLOBAL_XPUB is optional, and wallets such as BlueWallet omit it.
      // Without it, ownership rests on the per-input BIP32_DERIVATION checks
      // in validateMultisignaturePolicy below.
      if (checkGlobals && globalExtendedPublicKeyList.isNotEmpty) {
        if (wallet.keyStoreList.length != globalExtendedPublicKeyList.length) {
          return false;
        }
        List<String> pubInVaultList = [];
        for (KeyStore keyStore in wallet.keyStoreList) {
          pubInVaultList
              .add(keyStore.extendedPublicKey.serializeForPsbt(toXpub: true));
        }
        List<String> pubInPsbtList = [];
        for (DerivationPath derivationPath in globalExtendedPublicKeyList) {
          pubInPsbtList.add(derivationPath.publicKey);
        }
        pubInPsbtList.sort();
        pubInVaultList.sort();
        if (pubInVaultList.join('') != pubInPsbtList.join('')) {
          return false;
        }
      }
      // if (isFromCoconut == true &&
      //     (identifier != Codec.encodeHex(Hash.sha256(wallet.descriptor)))) {
      //   return false;
      // }
      try {
        validateMultisignaturePolicy(wallet,
            allowFinalizedForeignInputs: allowFinalizedForeignInputs);
        return true;
      } on PsbtException {
        return false;
      }
    } else if (wallet is TaprootVault) {
      if (checkGlobals && !_globalsMatchTaprootVault(wallet)) {
        return false;
      }
      try {
        validateTaprootPolicy(wallet,
            allowFinalizedForeignInputs: allowFinalizedForeignInputs);
        return true;
      } on PsbtException {
        return false;
      }
    } else {
      return false;
    }
  }

  bool _globalsMatchTaprootVault(TaprootVault wallet) {
    final Set<String> pubInVaultList = <String>{};
    for (KeyStore keyStore in wallet.keyStoreList) {
      pubInVaultList.add(
          '${keyStore.extendedPublicKey.serializeForPsbt(toXpub: true)}:'
          '${keyStore.masterFingerprint.toUpperCase()}:${wallet.derivationPath}');
    }
    for (Policy policy in wallet.policyList) {
      for (final KeyStore keyStore in policy.keyStoreList) {
        pubInVaultList.add(
            '${keyStore.extendedPublicKey.serializeForPsbt(toXpub: true)}:'
            '${keyStore.masterFingerprint.toUpperCase()}:${wallet.derivationPath}');
      }
    }
    if (pubInVaultList.length != globalExtendedPublicKeyList.length) {
      return false;
    }
    final Set<String> pubInPsbtList = globalExtendedPublicKeyList
        .map((entry) =>
            '${entry.publicKey}:${entry.masterFingerprint.toUpperCase()}:${entry.path}')
        .toSet();
    if (pubInPsbtList.length != globalExtendedPublicKeyList.length ||
        !pubInPsbtList.containsAll(pubInVaultList)) {
      return false;
    }
    if (isFromCoconut == true &&
        (identifier != Codec.encodeHex(Hash.sha256(wallet.descriptor)))) {
      return false;
    }
    return true;
  }

  /// Validates every P2WPKH input against [wallet]'s derived key and script.
  ///
  /// Throws when derivation metadata is forged or a witness UTXO does not
  /// belong to the single-signature vault.
  ///
  /// With [allowFinalizedForeignInputs], an input that is already finalized
  /// and has no derivation under the vault's master fingerprint is skipped as
  /// another party's, as in a payjoin (BIP 78, BIP 77). Every other input
  /// gets the full checks, and at least one must belong to the vault.
  void validateSingleSignaturePolicy(SingleSignatureVault wallet,
      {bool allowFinalizedForeignInputs = false}) {
    final Set<String> fingerprints = {wallet.keyStore.masterFingerprint};
    final List<int> ownedInputIndexes = _ownedInputIndexes(
        fingerprints,
        allowFinalizedForeignInputs,
        AddressType.p2wpkh,
        'PSBT is not a P2WPKH single-signature transaction.');

    for (final int inputIndex in ownedInputIndexes) {
      final PsbtInput input = inputs[inputIndex];
      final TransactionOutput? witnessUtxo = input.witnessUtxo;
      final List<DerivationPath>? derivations = input.bip32Derivation;
      if (witnessUtxo == null ||
          derivations == null ||
          derivations.length != 1) {
        throw PsbtException(PsbtErrorCode.missingMetadata,
            'Input is missing single-signature policy metadata.',
            inputIndex: inputIndex);
      }

      final DerivationPath derivation = derivations.single;
      final List<int> childPath = _validateWalletChildPath(
          derivation.path, wallet.derivationPath, inputIndex);
      final bool isChange = childPath[0] == 1;
      final int addressIndex = childPath[1];
      final String expectedPublicKey = wallet.keyStore
          .getPublicKey(addressIndex, isChange: isChange, isXOnly: false);

      if (derivation.masterFingerprint.toUpperCase() !=
              wallet.keyStore.masterFingerprint.toUpperCase() ||
          derivation.publicKey != expectedPublicKey) {
        throw PsbtException(PsbtErrorCode.signerMismatch,
            'Input derivation does not match the vault signer.',
            inputIndex: inputIndex);
      }

      final String expectedScriptPubKey =
          '0014${Codec.encodeHex(Hash.sha160fromHex(expectedPublicKey))}';
      if (witnessUtxo.scriptPubKey.rawSerialize() != expectedScriptPubKey) {
        throw PsbtException(PsbtErrorCode.utxoMismatch,
            'Input witness UTXO does not belong to the vault.',
            inputIndex: inputIndex);
      }
    }
  }

  /// Validates every P2WSH input against [wallet]'s complete multisig policy.
  ///
  /// Throws when an input's witness script, derivation metadata, or witness
  /// UTXO does not match the script independently derived from the vault.
  ///
  /// [allowFinalizedForeignInputs] works as in [validateSingleSignaturePolicy],
  /// with any of the vault's master fingerprints marking an input as ours.
  void validateMultisignaturePolicy(MultisignatureVault wallet,
      {bool allowFinalizedForeignInputs = false}) {
    final Set<String> fingerprints = {
      for (final KeyStore keyStore in wallet.keyStoreList)
        keyStore.masterFingerprint
    };
    final List<int> ownedInputIndexes = _ownedInputIndexes(
        fingerprints,
        allowFinalizedForeignInputs,
        AddressType.p2wsh,
        'PSBT is not a P2WSH multisignature transaction.');

    for (final int inputIndex in ownedInputIndexes) {
      final PsbtInput input = inputs[inputIndex];
      final TransactionOutput? witnessUtxo = input.witnessUtxo;
      final MultisignatureScript? witnessScript = input.witnessScript;
      final List<DerivationPath>? derivations = input.bip32Derivation;
      if (witnessUtxo == null || witnessScript == null || derivations == null) {
        throw PsbtException(PsbtErrorCode.missingMetadata,
            'Input is missing multisignature policy metadata.',
            inputIndex: inputIndex);
      }
      if (derivations.length != wallet.keyStoreList.length) {
        throw PsbtException(
            PsbtErrorCode.signerMismatch, 'Input has an invalid signer set.',
            inputIndex: inputIndex);
      }

      final Set<String> paths = derivations.map((entry) => entry.path).toSet();
      if (paths.length != 1) {
        throw PsbtException(PsbtErrorCode.policyMismatch,
            'Input has inconsistent derivation paths.',
            inputIndex: inputIndex);
      }
      final String path = paths.single;
      final List<String> vaultPathSegments = wallet.derivationPath.split('/');
      final List<String> inputPathSegments = path.split('/');
      final bool hasExpectedDepth =
          inputPathSegments.length == vaultPathSegments.length + 2;
      final bool hasExpectedPrefix = hasExpectedDepth &&
          inputPathSegments.sublist(0, vaultPathSegments.length).join('/') ==
              wallet.derivationPath;
      final int? change = hasExpectedDepth
          ? int.tryParse(inputPathSegments[vaultPathSegments.length])
          : null;
      final int? addressIndex = hasExpectedDepth
          ? int.tryParse(inputPathSegments[vaultPathSegments.length + 1])
          : null;
      if (!hasExpectedPrefix ||
          (change != 0 && change != 1) ||
          addressIndex == null ||
          addressIndex < 0) {
        throw PsbtException(PsbtErrorCode.derivationPathMismatch,
            'Input uses a path outside the vault.',
            inputIndex: inputIndex, context: {'path': path});
      }

      final String expectedWitnessScript = wallet.getWitnessScript(path);
      if (witnessScript.rawSerialize() != expectedWitnessScript) {
        throw PsbtException(PsbtErrorCode.policyMismatch,
            'Input does not match the vault multisig policy.',
            inputIndex: inputIndex);
      }

      final Set<String> expectedDerivations =
          wallet.keyStoreList.map((keyStore) {
        final String publicKey = keyStore.getPublicKey(
            WalletUtility.getAccountIndexFromDerivationPath(path),
            isChange: WalletUtility.isChangeFromDerivationPath(path));
        return '${keyStore.masterFingerprint.toUpperCase()}:$path:$publicKey';
      }).toSet();
      final Set<String> actualDerivations = derivations
          .map((entry) =>
              '${entry.masterFingerprint.toUpperCase()}:${entry.path}:${entry.publicKey}')
          .toSet();
      if (actualDerivations.length != derivations.length ||
          actualDerivations.length != expectedDerivations.length ||
          !actualDerivations.containsAll(expectedDerivations)) {
        throw PsbtException(PsbtErrorCode.signerMismatch,
            'Input derivations do not match the vault signer set.',
            inputIndex: inputIndex);
      }

      final String expectedScriptPubKey =
          '0020${Hash.sha256fromHex(expectedWitnessScript)}';
      if (witnessUtxo.scriptPubKey.rawSerialize() != expectedScriptPubKey) {
        throw PsbtException(PsbtErrorCode.utxoMismatch,
            'Input witness UTXO does not commit to the witness script.',
            inputIndex: inputIndex);
      }

      final Set<String> witnessPublicKeys = witnessScript
          .getPublicKeys()
          .map((key) => Codec.encodeHex(key))
          .toSet();
      for (final Signature signature in input.partialSig ?? <Signature>[]) {
        if (!witnessPublicKeys.contains(signature.publicKey)) {
          throw PsbtException(PsbtErrorCode.signerMismatch,
              'Input contains a signature outside the vault policy.',
              inputIndex: inputIndex);
        }
      }
    }
  }

  /// Validates every Taproot input against [wallet]'s complete policy.
  ///
  /// [allowFinalizedForeignInputs] works as in [validateSingleSignaturePolicy],
  /// with any key or policy signer's master fingerprint marking an input as
  /// ours. A foreign input must still carry its witness UTXO, because BIP 341
  /// signature hashes commit to every input's prevout.
  void validateTaprootPolicy(TaprootVault wallet,
      {bool allowFinalizedForeignInputs = false}) {
    final Set<String> fingerprints = {
      for (final KeyStore keyStore in wallet.keyStoreList)
        keyStore.masterFingerprint,
      for (final Policy policy in wallet.policyList)
        for (final KeyStore keyStore in policy.keyStoreList)
          keyStore.masterFingerprint
    };
    final List<int> ownedInputIndexes = _ownedInputIndexes(
        fingerprints,
        allowFinalizedForeignInputs,
        AddressType.p2tr,
        'PSBT is not a Taproot transaction.');
    for (int inputIndex = 0; inputIndex < inputs.length; inputIndex++) {
      if (!ownedInputIndexes.contains(inputIndex) &&
          inputs[inputIndex].witnessUtxo == null) {
        throw PsbtException(
            PsbtErrorCode.missingMetadata, 'Input is missing its witness UTXO.',
            inputIndex: inputIndex);
      }
    }

    for (final int inputIndex in ownedInputIndexes) {
      final PsbtInput input = inputs[inputIndex];
      final TransactionOutput? witnessUtxo = input.witnessUtxo;
      final List<DerivationPath>? derivations = input.tapBip32Derivation;
      if (witnessUtxo == null ||
          derivations == null ||
          derivations.isEmpty ||
          input.internalKey == null) {
        throw PsbtException(PsbtErrorCode.missingMetadata,
            'Input is missing Taproot policy metadata.',
            inputIndex: inputIndex);
      }

      final Set<String> paths = derivations.map((entry) => entry.path).toSet();
      if (paths.length != 1) {
        throw PsbtException(PsbtErrorCode.policyMismatch,
            'Input has inconsistent derivation paths.',
            inputIndex: inputIndex);
      }
      final String path = paths.single;
      final List<int> childPath =
          _validateWalletChildPath(path, wallet.derivationPath, inputIndex);
      final bool isChange = childPath[0] == 1;
      final int addressIndex = childPath[1];

      final String expectedInternalKey = Codec.encodeHex(
          wallet.getInternalKey(addressIndex, isChange: isChange));
      if (input.internalKey != expectedInternalKey) {
        throw PsbtException(PsbtErrorCode.policyMismatch,
            'Input has an invalid Taproot internal key.',
            inputIndex: inputIndex);
      }
      final String expectedMerkleRoot = Codec.encodeHex(
          wallet.getMerkleRoot(addressIndex, isChange: isChange));
      if ((input.tapMerkleRoot ?? '') != expectedMerkleRoot) {
        throw PsbtException(PsbtErrorCode.policyMismatch,
            'Input has an invalid Taproot merkle root.',
            inputIndex: inputIndex);
      }

      final String expectedScriptPubKey =
          '5120${Codec.encodeHex(wallet.getOutputKey(addressIndex, isChange: isChange))}';
      if (witnessUtxo.scriptPubKey.rawSerialize() != expectedScriptPubKey) {
        throw PsbtException(PsbtErrorCode.utxoMismatch,
            'Input witness UTXO does not match the Taproot policy.',
            inputIndex: inputIndex);
      }

      if (input.tapLeafScript != null) {
        _validateTaprootScriptPath(input, wallet, inputIndex, addressIndex,
            isChange, path, derivations);
      } else {
        _validateTaprootKeyPath(input, wallet, inputIndex, addressIndex,
            isChange, path, derivations);
      }
    }
  }

  /// Indexes of the inputs a policy validator must check, after confirming
  /// that they share [expectedType].
  ///
  /// The validators exist because a PSBT can carry forged derivations that
  /// make someone else's input or script look like the vault's, or a witness
  /// UTXO that misstates what the vault is spending. Skipping a foreign input
  /// does not reopen that: an input naming any of [fingerprints] is never
  /// foreign and gets every check, and a foreign input is already finalized,
  /// so the vault never signs it and nothing about it is attributed to the
  /// vault. Its witness UTXO is the other party's unverified claim.
  List<int> _ownedInputIndexes(
      Set<String> fingerprints,
      bool allowFinalizedForeignInputs,
      AddressType expectedType,
      String mismatchMessage) {
    if (inputs.isEmpty) {
      throw PsbtException(PsbtErrorCode.policyMismatch, mismatchMessage);
    }
    final List<int> ownedInputIndexes = [
      for (int inputIndex = 0; inputIndex < inputs.length; inputIndex++)
        if (!allowFinalizedForeignInputs ||
            !_isFinalizedForeignInput(inputs[inputIndex], fingerprints))
          inputIndex
    ];
    if (ownedInputIndexes.isEmpty) {
      throw PsbtException(PsbtErrorCode.missingMetadata,
          'PSBT has no input that belongs to the vault.');
    }
    final AddressType? ownedType = ownedInputIndexes
        .map((inputIndex) => _derivationAddressType(inputs[inputIndex]))
        .nonNulls
        .firstOrNull;
    final AddressType? type =
        allowFinalizedForeignInputs ? ownedType : addressType;
    if (type != expectedType) {
      throw PsbtException(PsbtErrorCode.policyMismatch, mismatchMessage);
    }
    return ownedInputIndexes;
  }

  /// Whether [input] was finalized by another party: it has a final
  /// scriptSig or witness and no derivation under any of [fingerprints].
  static bool _isFinalizedForeignInput(
      PsbtInput input, Set<String> fingerprints) {
    if (!input.isFinalized) {
      return false;
    }
    final Set<String> ownFingerprints =
        fingerprints.map((fingerprint) => fingerprint.toUpperCase()).toSet();
    return ![
      ...?input.bip32Derivation,
      ...?input.tapBip32Derivation,
    ].any(
        (derivation) => ownFingerprints.contains(derivation.masterFingerprint));
  }

  static List<int> _validateWalletChildPath(
      String path, String walletPath, int inputIndex) {
    final List<String> walletSegments = walletPath.split('/');
    final List<String> inputSegments = path.split('/');
    if (inputSegments.length != walletSegments.length + 2 ||
        inputSegments.sublist(0, walletSegments.length).join('/') !=
            walletPath) {
      throw PsbtException(PsbtErrorCode.derivationPathMismatch,
          'Input uses a path outside the vault.',
          inputIndex: inputIndex, context: {'path': path});
    }
    final int? change = int.tryParse(inputSegments[walletSegments.length]);
    final int? addressIndex =
        int.tryParse(inputSegments[walletSegments.length + 1]);
    if ((change != 0 && change != 1) ||
        addressIndex == null ||
        addressIndex < 0) {
      throw PsbtException(PsbtErrorCode.derivationPathMismatch,
          'Input uses an invalid vault child path.',
          inputIndex: inputIndex, context: {'path': path});
    }
    return <int>[change!, addressIndex];
  }

  static void _validateTaprootKeyPath(
      PsbtInput input,
      TaprootVault wallet,
      int inputIndex,
      int addressIndex,
      bool isChange,
      String path,
      List<DerivationPath> derivations) {
    final Set<String> expectedDerivations = wallet.keyStoreList.map((keyStore) {
      final String publicKey = keyStore.getPublicKey(addressIndex,
          isChange: isChange, isXOnly: true, applyTweak: false);
      return '${keyStore.masterFingerprint.toUpperCase()}:$path:$publicKey';
    }).toSet();
    final Set<String> actualDerivations = derivations
        .where((entry) => entry.leafHashes.isEmpty)
        .map((entry) =>
            '${entry.masterFingerprint.toUpperCase()}:${entry.path}:${entry.publicKey}')
        .toSet();
    if (derivations.any((entry) => entry.leafHashes.isNotEmpty) ||
        actualDerivations.length != derivations.length ||
        actualDerivations.length != expectedDerivations.length ||
        !actualDerivations.containsAll(expectedDerivations)) {
      throw PsbtException(PsbtErrorCode.signerMismatch,
          'Input derivations do not match the Taproot key policy.',
          inputIndex: inputIndex);
    }

    if (wallet.keyStoreList.length == 1) {
      if (input.muSig2AggregatedPublicKey != null ||
          input.muSig2ParticipantPubkeys != null) {
        throw PsbtException(PsbtErrorCode.policyMismatch,
            'Input has unexpected MuSig2 metadata.',
            inputIndex: inputIndex);
      }
      return;
    }

    final List<String>? participants = input.muSig2ParticipantPubkeys;
    final String? aggregatedPublicKey = input.muSig2AggregatedPublicKey;
    final Set<String> expectedParticipants = wallet.keyStoreList
        .map((keyStore) => keyStore.getPublicKey(addressIndex,
            isChange: isChange, isXOnly: false, applyTweak: false))
        .toSet();
    if (participants == null ||
        aggregatedPublicKey == null ||
        participants.length != expectedParticipants.length ||
        participants.toSet().length != participants.length ||
        !participants.toSet().containsAll(expectedParticipants)) {
      throw PsbtException(PsbtErrorCode.signerMismatch,
          'Input has an invalid MuSig2 signer set.',
          inputIndex: inputIndex);
    }
    final String expectedAggregatedPublicKey = Codec.encodeHex(
        wallet.getAggregatedPublicKey(addressIndex,
            isChange: isChange, isXOnly: false));
    if (aggregatedPublicKey != expectedAggregatedPublicKey) {
      throw PsbtException(PsbtErrorCode.signerMismatch,
          'Input has an invalid MuSig2 aggregated public key.',
          inputIndex: inputIndex);
    }
  }

  static void _validateTaprootScriptPath(
      PsbtInput input,
      TaprootVault wallet,
      int inputIndex,
      int addressIndex,
      bool isChange,
      String path,
      List<DerivationPath> derivations) {
    final String actualScript = input.tapLeafScript!.rawSerialize();
    final int policyIndex = wallet.policyList.indexWhere((policy) =>
        policy.toScript(addressIndex, isChange: isChange).rawSerialize() ==
        actualScript);
    if (policyIndex < 0 ||
        wallet.policyList[policyIndex].keyStoreList.isEmpty) {
      throw PsbtException(PsbtErrorCode.policyMismatch,
          'Input uses an unknown Taproot script policy.',
          inputIndex: inputIndex);
    }
    final Policy policy = wallet.policyList[policyIndex];
    final String expectedControlBlock =
        wallet.getControlBlock(policyIndex, addressIndex, isChange: isChange);
    if (input.controlBlock != expectedControlBlock) {
      throw PsbtException(PsbtErrorCode.policyMismatch,
          'Input has an invalid Taproot control block.',
          inputIndex: inputIndex);
    }

    final String leafHash = Codec.encodeHex(
        policy.getTapleafHash(addressIndex, isChange: isChange));
    // Signers of the leaf, keyed by the x-only public key the PSBT carries.
    final Map<String, KeyStore> policyKeyStores = <String, KeyStore>{
      for (final KeyStore keyStore in policy.keyStoreList)
        keyStore.getPublicKey(addressIndex,
            isChange: isChange, isXOnly: true, applyTweak: false): keyStore
    };

    if (derivations.isEmpty ||
        derivations.length > policyKeyStores.length ||
        derivations.map((entry) => entry.publicKey).toSet().length !=
            derivations.length) {
      throw PsbtException(PsbtErrorCode.signerMismatch,
          'Input derivation does not match the Taproot script policy.',
          inputIndex: inputIndex);
    }
    for (final DerivationPath derivation in derivations) {
      final KeyStore? keyStore = policyKeyStores[derivation.publicKey];
      if (keyStore == null ||
          derivation.masterFingerprint != keyStore.masterFingerprint ||
          derivation.path != path ||
          derivation.leafHashes.length != 1 ||
          derivation.leafHashes.single != leafHash) {
        throw PsbtException(PsbtErrorCode.signerMismatch,
            'Input derivation does not match the Taproot script policy.',
            inputIndex: inputIndex);
      }
    }
    for (final Signature signature in input.tapScriptSig ?? <Signature>[]) {
      if (!policyKeyStores.containsKey(signature.publicKey)) {
        throw PsbtException(PsbtErrorCode.signerMismatch,
            'Input contains a signature outside the Taproot script policy.',
            inputIndex: inputIndex);
      }
    }
  }

  /// @nodoc
  Psbt(this.psbtMap) {
    unsignedTransaction =
        Transaction.parseUnsignedTransaction(psbtMap["global"]["00"]);

    // instantiate global
    psbtMap["global"].keys.forEach((key) {
      if (key.startsWith('01')) {
        String publicKey = key.substring(2);
        final DerivationPath derivation =
            DerivationPath.fromBip32(publicKey, psbtMap["global"][key]);
        extendedPublicKeyList.add(derivation);
        globalExtendedPublicKeyList.add(derivation);
      }
      if (key.startsWith('fc07636f636f6e757401')) {
        isFromCoconut = true;
        identifier = psbtMap["global"][key];
      }
    });

    // instantiate each input
    for (int i = 0; i < psbtMap["inputs"].length; i++) {
      TransactionOutput? witnessUtxo;
      if (psbtMap["inputs"][i].containsKey("01")) {
        witnessUtxo = TransactionOutput.parse(psbtMap["inputs"][i]["01"]);
      }
      int? sighashType;
      if (psbtMap["inputs"][i].containsKey("03")) {
        final Uint8List sighashBytes =
            Codec.decodeHex(psbtMap["inputs"][i]["03"]);
        if (sighashBytes.length != 4) {
          throw FormatException('Invalid PSBT input sighash type length.');
        }
        sighashType = Converter.littleEndianToInt(sighashBytes);
      }

      List<DerivationPath> inputDerivationPathList = [];
      List<Signature> partialSigList = [];
      List<String> finalScriptWitness = [];
      String? finalScriptSig;
      MultisignatureScript? witnessScript;

      // for every taproot
      List<DerivationPath> tapBip32Derivation = [];
      String? internalKey;

      // for key path spending
      String? taprootKeyPathSpendingSignature;

      // field for musig2
      String? muSig2AggregatedPublicKey;
      List<String>? muSig2participantPubKeyList;
      Map<String, String>? muSig2PubNonces;
      List<Signature>? muSig2PartialSigs;

      // field for script path spending
      String? tapLeafHash;
      Script? tapLeafScript;
      String? controlBlock;
      String? tapMerkleRoot;
      List<Signature> tapScriptSigList = [];

      psbtMap["inputs"][i].keys.forEach((key) {
        // 06 : BIP32_DERIVATION
        if (key.startsWith('06')) {
          String publicKey = key.substring(2);
          inputDerivationPathList.add(
              DerivationPath.fromBip32(publicKey, psbtMap["inputs"][i][key]));
        }
        // 02 : PARTIAL_SIG
        if (key.startsWith('02')) {
          String publicKey = key.substring(2);
          String signature = psbtMap["inputs"][i][key];
          partialSigList.add(Signature(signature, publicKey));
        }
        // 05 : WITNESS_SCRIPT
        if (key.startsWith('05')) {
          String script = psbtMap["inputs"][i][key];
          String size =
              Codec.encodeHex(Codec.encodeVariableInteger(script.length ~/ 2));
          witnessScript = MultisignatureScript.parse(size + script);
        }
        // 07 : FINAL_SCRIPTSIG
        if (key == '07') {
          finalScriptSig = psbtMap["inputs"][i][key];
        }
        // 08 : FINAL_SCRIPTWITNESS
        if (key.startsWith('08')) {
          finalScriptWitness
              .addAll(_parseScriptWitness(psbtMap["inputs"][i][key]));
        }
        // 19 : TAP_KEY_SIG
        if (key.startsWith('13')) {
          taprootKeyPathSpendingSignature = psbtMap["inputs"][i][key];
        }

        // 20 : TAP_SCRIPT_SIG (non-standard simplified encoding: 0x14 || pubkey -> signature)
        if (key.startsWith('14')) {
          String publicKey = key.substring(2);
          String signature = psbtMap["inputs"][i][key];
          tapScriptSigList.add(Signature(signature, publicKey));
        }

        //21 : TAP_LEAF_SCRIPT
        if (key.startsWith('15')) {
          // Key is: 0x15 || control_block. Store only the control_block bytes.
          controlBlock = key.substring(2);
          String script = psbtMap["inputs"][i][key];

          // Value is: raw_tapscript || leaf_version (1 byte).
          final String rawScriptHex =
              psbtMap["inputs"][i][key].substring(0, script.length - 2);
          tapLeafScript = Script(Script.parseToCommand(Uint8List.fromList([
            ...Codec.encodeVariableInteger(rawScriptHex.length ~/ 2),
            ...Codec.decodeHex(rawScriptHex),
          ])));
        }
        // 23 : INTERNAL_KEY_XONLY
        if (key.startsWith('17')) {
          internalKey = psbtMap["inputs"][i][key];
        }

        // 22 : TAP_BIP32_DERIVATION
        if (key.startsWith('16')) {
          tapBip32Derivation.add(DerivationPath.fromTaproot(
              key.substring(2), psbtMap["inputs"][i][key]));
        }

        // 24 : TAP_MERKLE_ROOT
        if (key.startsWith('18')) {
          tapMerkleRoot = psbtMap["inputs"][i][key];
        }

        // 26: 'MUSIG2_PARTICIPANT_PUBKEY',
        if (key.startsWith('1a')) {
          muSig2AggregatedPublicKey = key.substring(2);
          String concatenatedPubKeys = psbtMap["inputs"][i][key];
          muSig2participantPubKeyList ??= [];
          if (concatenatedPubKeys.length % 66 != 0) {
            throw FormatException(
                "Invalid participant public key list: length is not multiple of 66 (got ${concatenatedPubKeys.length})");
          }
          int numberOfKeys = concatenatedPubKeys.length ~/ 66;
          for (int i = 0; i < numberOfKeys; i++) {
            final hexPart = concatenatedPubKeys.substring(i * 66, (i + 1) * 66);
            muSig2participantPubKeyList!.add(hexPart);
          }
          // muSig2participantPubKeyList!.sort();
        }

        // 27: 'MUSIG2_PUB_NONCE'
        if (key.startsWith('1b')) {
          muSig2PubNonces ??= {};
          String publicKey = key.substring(2);
          muSig2PubNonces![publicKey] = psbtMap["inputs"][i][key];
        }

        // 28: 'MUSIG2_PARTIAL_SIG',
        if (key.startsWith('1c')) {
          muSig2PartialSigs ??= [];
          String publicKey = key.substring(2);
          String signature = psbtMap["inputs"][i][key];
          muSig2PartialSigs!.add(Signature(signature, publicKey));
        }
      });

      // Set psbt input
      PsbtInput input;
      if (inputDerivationPathList.isNotEmpty) {
        input = PsbtInput.forSegwit(
            witnessUtxo, inputDerivationPathList, partialSigList,
            witnessScript: witnessScript);
      } else if (tapBip32Derivation.isNotEmpty &&
          muSig2AggregatedPublicKey == null &&
          tapLeafScript == null) {
        input = PsbtInput.forKeyPathSpending(internalKey, witnessUtxo,
            tapBip32Derivation, taprootKeyPathSpendingSignature,
            tapMerkleRoot: tapMerkleRoot);
      } else if (tapBip32Derivation.isNotEmpty &&
          muSig2AggregatedPublicKey != null &&
          tapLeafScript == null) {
        input = PsbtInput.forMuSig2(
            internalKey,
            witnessUtxo,
            tapBip32Derivation,
            muSig2AggregatedPublicKey,
            muSig2participantPubKeyList,
            muSig2PubNonces,
            muSig2PartialSigs,
            tapMerkleRoot);
      } else if (tapBip32Derivation.isNotEmpty && tapLeafScript != null) {
        input = PsbtInput.forScriptPathSpending(
            internalKey,
            witnessUtxo,
            tapBip32Derivation,
            tapLeafHash,
            tapLeafScript,
            controlBlock,
            tapMerkleRoot);
        if (tapScriptSigList.isNotEmpty) {
          input.tapScriptSig = tapScriptSigList;
        }
      } else {
        input = PsbtInput.forSignatureOnly(witnessUtxo, partialSigList,
            witnessScript: witnessScript);
      }
      if (finalScriptWitness.isNotEmpty) {
        input.finalScriptWitness = finalScriptWitness;
      }
      input.finalScriptSig = finalScriptSig;
      input.sighashType = sighashType;
      inputs.add(input);
    }

    for (int i = 0; i < psbtMap["outputs"].length; i++) {
      int? amount;
      ScriptPublicKey? script;
      // if (psbtMap["outputs"][i].containsKey("03")) {
      //   amount = Converter.littleEndianToInt(
      //       Codec.decodeHex(psbtMap["outputs"][i]["03"]));
      // }

      // if (psbtMap["outputs"][i].containsKey("04")) {
      //   script = ScriptPublicKey.parse(psbtMap["outputs"][i]["04"]);
      // }
      amount = unsignedTransaction!.outputs[i].amount;
      script = unsignedTransaction!.outputs[i].scriptPubKey;

      final List<DerivationPath> outputDerivationPaths = <DerivationPath>[];
      final List<DerivationPath> outputTaprootDerivationPaths =
          <DerivationPath>[];
      MultisignatureScript? witnessScript;
      psbtMap["outputs"][i].keys.forEach((key) {
        if (key.startsWith('01')) {
          String script = psbtMap["outputs"][i][key];
          String size =
              Codec.encodeHex(Codec.encodeVariableInteger(script.length ~/ 2));
          witnessScript = MultisignatureScript.parse(size + script);
        } else if (key.startsWith('02')) {
          String publicKey = key.substring(2);
          outputDerivationPaths.add(
              DerivationPath.fromBip32(publicKey, psbtMap["outputs"][i][key]));
        } else if (key.startsWith('07')) {
          outputTaprootDerivationPaths.add(DerivationPath.fromTaproot(
              key.substring(2), psbtMap["outputs"][i][key]));
        }
      });
      outputs.add(PsbtOutput(outputDerivationPaths, amount, script,
          tapBip32Derivations: outputTaprootDerivationPaths,
          witnessScript: witnessScript));
    }
  }

  /// Generate the PSBT to base64 string.
  String serialize() {
    _updatePsbtMap();
    List<int> psbtBytes = [0x70, 0x73, 0x62, 0x74, 0xff];
    //Global
    psbtBytes.addAll(_serializeKeyMap(psbtMap["global"]));
    psbtBytes.add(0x00);
    List<dynamic> inputList = psbtMap["inputs"];
    for (int i = 0; i < inputList.length; i++) {
      psbtBytes.addAll(_serializeKeyMap(inputList[i]));
      psbtBytes.add(0x00);
    }
    List<dynamic> outputList = psbtMap["outputs"];
    for (int i = 0; i < outputList.length; i++) {
      psbtBytes.addAll(_serializeKeyMap(outputList[i]));
      psbtBytes.add(0x00);
    }

    // psbtBytes.add(0x00);
    return base64Encode(psbtBytes);
  }

  void _updatePsbtMap() {
    for (int i = 0; i < inputs.length; i++) {
      if (inputs[i].partialSig != null) {
        for (Signature signature in inputs[i].partialSig!) {
          if (!psbtMap["inputs"][i].keys.contains("02${signature.publicKey}")) {
            psbtMap["inputs"][i]["02${signature.publicKey}"] =
                signature.signature;
          }
        }
      }
      if (inputs[i].tapKeySig != null) {
        if (!psbtMap["inputs"][i].keys.contains("13")) {
          psbtMap["inputs"][i]["13"] = inputs[i].tapKeySig!;
        }
      }
      if (inputs[i].muSig2PartialSigs != null) {
        for (Signature signature in inputs[i].muSig2PartialSigs!) {
          if (!psbtMap["inputs"][i].keys.contains("1c${signature.publicKey}")) {
            psbtMap["inputs"][i]["1c${signature.publicKey}"] =
                signature.signature;
          }
        }
      }
      if (inputs[i].tapScriptSig != null) {
        for (final Signature signature in inputs[i].tapScriptSig!) {
          final String key = "14${signature.publicKey}";
          if (!psbtMap["inputs"][i].keys.contains(key)) {
            psbtMap["inputs"][i][key] = signature.signature;
          }
        }
      }
      if (inputs[i].muSig2PubNonces != null) {
        for (String publicKey in inputs[i].muSig2PubNonces!.keys) {
          psbtMap["inputs"][i]["1b$publicKey"] =
              inputs[i].muSig2PubNonces![publicKey]!;
        }
      }
      if (inputs[i].tapMerkleRoot != null) {
        if (!psbtMap["inputs"][i].keys.contains("18")) {
          psbtMap["inputs"][i]["18"] = inputs[i].tapMerkleRoot!;
        }
      }
    }
  }

  /// Returns the hexadecimal PSBT key-value map used for serialization.
  Map<String, dynamic> toKeyMap() {
    return psbtMap;
  }

  List<int> _serializeKeyMap(Map<String, dynamic> map) {
    List<int> globalBytes = [];
    map.forEach((key, value) {
      List<int> keyBytes = Codec.decodeHex(key);
      globalBytes += Codec.encodeVariableInteger(keyBytes.length);
      globalBytes += keyBytes;
      List<int> valueBytes = Codec.decodeHex(value);
      globalBytes += Codec.encodeVariableInteger(valueBytes.length);
      globalBytes += valueBytes;
    });
    return globalBytes;
  }

  /// Create a PSBT from a Transaction object.
  factory Psbt.fromTransaction(Transaction tx, WalletBase wallet) {
    if (!wallet.addressType.isSegwit) {
      throw Exception('Only Segwit address type is supported');
    }

    if (tx.utxoList.isEmpty) {
      throw PsbtException(
          PsbtErrorCode.missingMetadata, 'Transaction has no UTXOs.');
    }
    if (tx.inputs.length != tx.utxoList.length) {
      throw PsbtException(PsbtErrorCode.transactionInputMismatch,
          'Transaction input and UTXO count mismatch.', context: {
        'inputCount': tx.inputs.length,
        'utxoCount': tx.utxoList.length
      });
    }
    final Set<String> outpoints = <String>{};
    for (int i = 0; i < tx.inputs.length; i++) {
      final TransactionInput input = tx.inputs[i];
      final Utxo utxo = tx.utxoList[i];
      if (input.transactionHash.toLowerCase() !=
              utxo.transactionHash.toLowerCase() ||
          input.index != utxo.index) {
        throw PsbtException(PsbtErrorCode.utxoMismatch,
            'Transaction input and UTXO outpoint mismatch.',
            inputIndex: i,
            context: {
              'transactionHash': utxo.transactionHash,
              'index': utxo.index
            });
      }
      final String outpoint =
          '${utxo.transactionHash.toLowerCase()}:${utxo.index}';
      if (!outpoints.add(outpoint)) {
        throw PsbtException(PsbtErrorCode.duplicateUtxo,
            'Duplicate transaction input outpoint.',
            inputIndex: i, context: {'outpoint': outpoint});
      }
    }

    late SingleSignatureWalletBase singleSignatureWallet;
    if (wallet is SingleSignatureWalletBase) {
      singleSignatureWallet = wallet;
    }

    late MultisignatureWalletBase multisignatureWallet;
    if (wallet is MultisignatureWalletBase) {
      multisignatureWallet = wallet;
    }

    late TaprootWalletBase taprootWallet;
    if (wallet is TaprootWalletBase) {
      taprootWallet = wallet;
    }

    Map<String, dynamic> psbtData = {"global": {}, "inputs": [], "outputs": []};

    //Global
    Map<String, dynamic> globalData = {};
    globalData["fc07636f636f6e757401"] =
        Codec.encodeHex(Hash.sha256(wallet.descriptor));
    String txKey = getKeyType(globalKeyType, 'UNSIGNED_TX');
    globalData[txKey] = tx._serializeLegacy(); //old serialze format BIP0174

    if (wallet.addressType.isSingleSignature) {
      KeyStore keyStore = singleSignatureWallet.keyStore;
      String key =
          "${getKeyType(globalKeyType, 'XPUB')}${keyStore.extendedPublicKey.serializeForPsbt(toXpub: true)}";
      String value =
          "${keyStore.masterFingerprint}${Codec.encodeHex(_serializeDerivationPath(wallet.derivationPath))}";
      globalData[key] = value;
    }

    if (wallet.addressType.isMultisignature) {
      for (KeyStore keyStore in multisignatureWallet.keyStoreList) {
        String key =
            "${getKeyType(globalKeyType, 'XPUB')}${keyStore.extendedPublicKey.serializeForPsbt(toXpub: true)}";
        String value =
            "${keyStore.masterFingerprint}${Codec.encodeHex(_serializeDerivationPath(wallet.derivationPath))}";
        globalData[key] = value;
      }
    }

    if (wallet.addressType.isTaproot) {
      for (KeyStore keyStore in taprootWallet.keyStoreList) {
        String key =
            "${getKeyType(globalKeyType, 'XPUB')}${keyStore.extendedPublicKey.serializeForPsbt(toXpub: true)}";
        String value =
            "${keyStore.masterFingerprint}${Codec.encodeHex(_serializeDerivationPath(wallet.derivationPath))}";
        globalData[key] = value;
      }
      for (Policy policy in taprootWallet.policyList) {
        for (KeyStore keyStore in policy.keyStoreList) {
          String key =
              "${getKeyType(globalKeyType, 'XPUB')}${keyStore.extendedPublicKey.serializeForPsbt(toXpub: true)}";
          String value =
              "${keyStore.masterFingerprint}${Codec.encodeHex(_serializeDerivationPath(wallet.derivationPath))}";
          globalData[key] = value;
        }
      }
    }

    psbtData["global"] = globalData;
    //Input
    List<TransactionOutput> witnessUtxoList = [];

    for (int i = 0; i < tx.inputs.length; i++) {
      String receivedAddress =
          wallet.getAddressWithDerivationPath(tx.utxoList[i].derivationPath);
      TransactionOutput output =
          TransactionOutput.forPayment(tx.utxoList[i].amount, receivedAddress);
      witnessUtxoList.add(output);
    }
    for (int i = 0; i < tx.inputs.length; i++) {
      Map<String, dynamic> inputData = {};
      String witnessUtxoKey = getKeyType(inputKeyType, 'WITNESS_UTXO');
      inputData[witnessUtxoKey] = witnessUtxoList[i].serialize();

      if (!wallet.addressType.isTaproot) {
        String sigHashTypeKey = getKeyType(inputKeyType, 'SIGHASH_TYPE');
        inputData[sigHashTypeKey] =
            Codec.encodeHex(Converter.intToLittleEndianBytes(1, 4));
      }

      // Each address type
      if (wallet.addressType == AddressType.p2wpkh) {
        String bip32DerivationKeyType =
            getKeyType(inputKeyType, 'BIP32_DERIVATION');
        String publicKey = singleSignatureWallet.keyStore.getPublicKey(
            tx.utxoList[i].accountIndex,
            isChange: tx.utxoList[i].isChange);
        String fingerPrint = singleSignatureWallet.keyStore.masterFingerprint;

        inputData[bip32DerivationKeyType + publicKey] = fingerPrint +
            Codec.encodeHex(
                _serializeDerivationPath(tx.utxoList[i].derivationPath));

        if (tx.inputs[i].witnessList.isNotEmpty) {
          String partialSigKeyType = getKeyType(inputKeyType, 'PARTIAL_SIG');
          String publicKey = tx.inputs[i].witnessList[0];
          String signature = tx.inputs[i].witnessList[1];
          inputData[partialSigKeyType + publicKey] = signature;
        }
      } else if (wallet.addressType == AddressType.p2wsh) {
        String bip32DerivationKeyType =
            getKeyType(inputKeyType, 'BIP32_DERIVATION');
        for (KeyStore keyStore in multisignatureWallet.keyStoreList) {
          String publicKey = keyStore.getPublicKey(tx.utxoList[i].accountIndex,
              isChange: tx.utxoList[i].isChange);

          String fingerPrint = keyStore.masterFingerprint;
          inputData[bip32DerivationKeyType + publicKey] = fingerPrint +
              Codec.encodeHex(
                  _serializeDerivationPath(tx.utxoList[i].derivationPath));
        }
        String witnessScriptKey = getKeyType(inputKeyType, 'WITNESS_SCRIPT');
        String witnessScript = multisignatureWallet
            .getWitnessScript(tx.utxoList[i].derivationPath);
        inputData[witnessScriptKey] = witnessScript;

        if (tx.inputs[i].witnessList.isNotEmpty) {
          String partialSigKeyType = getKeyType(inputKeyType, 'PARTIAL_SIG');
          String publicKey = tx.inputs[i].witnessList[0];
          String signature = tx.inputs[i].witnessList[1];
          inputData[partialSigKeyType + publicKey] = signature;
        }
      } else if (wallet.addressType == AddressType.p2tr) {
        final Uint8List tapMerkleRoot = taprootWallet.getMerkleRoot(
          tx.utxoList[i].accountIndex,
          isChange: tx.utxoList[i].isChange,
        );
        //TAP_MERKLE_ROOT
        if (tapMerkleRoot.isNotEmpty) {
          String tapMerkleRootKeyType =
              getKeyType(inputKeyType, 'TAP_MERKLE_ROOT');
          inputData[tapMerkleRootKeyType] = Codec.encodeHex(tapMerkleRoot);
        }

        //TAP_INTERNAL_KEY
        String tapInternalKeyType =
            getKeyType(inputKeyType, 'TAP_INTERNAL_KEY');
        Uint8List internalKey = taprootWallet.getInternalKey(
            tx.utxoList[i].accountIndex,
            isChange: tx.utxoList[i].isChange);
        inputData[tapInternalKeyType] = Codec.encodeHex(internalKey);

        if (tx._appliedPolicy != null) {
          // Policy included
          // TAP_BIP32_DERIVATION
          final Policy appliedPolicy = tx._appliedPolicy!;
          if (appliedPolicy.keyStoreList.isEmpty) {
            throw PsbtException(
                PsbtErrorCode.policyMismatch, 'Applied policy has no signer.',
                inputIndex: i);
          }

          String tapBip32DerivationKeyType =
              getKeyType(inputKeyType, 'TAP_BIP32_DERIVATION');
          String policy = Codec.encodeHex(appliedPolicy.getTapleafHash(
              tx.utxoList[i].accountIndex,
              isChange: tx.utxoList[i].isChange));
          // One entry per signer of the leaf; each commits to the same leaf hash.
          for (KeyStore keyStore in appliedPolicy.keyStoreList) {
            String publicKey = keyStore.getPublicKey(
                tx.utxoList[i].accountIndex,
                isChange: tx.utxoList[i].isChange,
                isXOnly: false);
            String fingerPrint = keyStore.masterFingerprint;
            inputData[tapBip32DerivationKeyType + publicKey.substring(2)] =
                "01$policy$fingerPrint${Codec.encodeHex(_serializeDerivationPath(tx.utxoList[i].derivationPath))}";
          }

          // TAP_LEAF_SCRIPT
          String tapLeafScriptType =
              getKeyType(inputKeyType, 'TAP_LEAF_SCRIPT');
          final int policyIndex = taprootWallet.policyList.indexWhere(
              (p) => p.toMiniscript() == appliedPolicy.toMiniscript());
          if (policyIndex < 0) {
            throw PsbtException(PsbtErrorCode.policyMismatch,
                'Applied policy was not found in wallet policy list.',
                inputIndex: i);
          }
          String controlBlock = taprootWallet.getControlBlock(
              policyIndex, tx.utxoList[i].accountIndex,
              isChange: tx.utxoList[i].isChange);
          // PSBT TapLeafScript value must be raw tapscript bytes + leaf version.
          String leafScript = appliedPolicy
              .toScript(tx.utxoList[i].accountIndex,
                  isChange: tx.utxoList[i].isChange)
              .rawSerialize();
          inputData[tapLeafScriptType + controlBlock] = '${leafScript}c0';
        } else {
          // No policy applied
          List<String> publicKeys = [];
          // TAP_BIP32_DERIVATION
          for (KeyStore keyStore in taprootWallet.keyStoreList) {
            String tapBip32DerivationKeyType =
                getKeyType(inputKeyType, 'TAP_BIP32_DERIVATION');
            String publicKey = keyStore.getPublicKey(
                tx.utxoList[i].accountIndex,
                isChange: tx.utxoList[i].isChange,
                isXOnly: false);
            publicKeys.add(publicKey);

            String fingerPrint = keyStore.masterFingerprint;

            inputData[tapBip32DerivationKeyType + publicKey.substring(2)] =
                "00$fingerPrint${Codec.encodeHex(_serializeDerivationPath(tx.utxoList[i].derivationPath))}";
          }
          if (taprootWallet.keyStoreList.length == 1) {
            // Key path spending
            if (tx.inputs[i].witnessList.isNotEmpty) {
              String taprootKeySpendSignature =
                  getKeyType(inputKeyType, 'TAP_KEY_SIG');
              inputData[taprootKeySpendSignature] = tx.inputs[i].witnessList[0];
            }
            if (tx.inputs[i].witnessList.length == 1) {
              String taprootKeySpendSignature =
                  getKeyType(inputKeyType, 'PSBT_IN_TAP_KEY_SIG');
              inputData[taprootKeySpendSignature] = tx.inputs[i].witnessList[0];
            }
          } else if (taprootWallet.keyStoreList.length > 1) {
            // MUSIG2_PARTICIPANT_PUBKEY
            String musig2ParticipantPubKeyType =
                getKeyType(inputKeyType, 'MUSIG2_PARTICIPANT_PUBKEY');
            String aggregatePubKey = Codec.encodeHex(taprootWallet
                .getAggregatedPublicKey(tx.utxoList[i].accountIndex,
                    isChange: tx.utxoList[i].isChange, isXOnly: false));
            inputData[musig2ParticipantPubKeyType + aggregatePubKey] =
                publicKeys.join();

            // String musig2PubNonceType =
            //     getKeyType(inputKeyType, 'MUSIG2_PUB_NONCE');
            for (int keyStoreIndex = 0;
                keyStoreIndex < taprootWallet.keyStoreList.length;
                keyStoreIndex++) {
              // MUSIG2_PUB_NONCE
              // if (multisignatureWallet.keyStoreList[keyStoreIndex].hasSeed) {
              //   inputData[musig2PubNonceType + publicKeys[keyStoreIndex]] =
              //       multisignatureWallet.keyStoreList[keyStoreIndex]
              //           .getMuSig2PublicNonce(
              //               tx.getTaprootSigHash(i, witnessUtxoList),
              //               aggregatePubKey,
              //               tx.utxoList[i].accountIndex,
              //               tx.utxoList[i].isChange);
              // }
            }
          }
        }
      }
      psbtData["inputs"].add(inputData);
    }

    //output
    for (int i = 0; i < tx.outputs.length; i++) {
      Map<String, dynamic> outputData = {};
      // String amountKey = getKeyType(outputKeyType, 'AMOUNT');
      // outputData[amountKey] = Codec.encodeHex(
      //     Converter.intToLittleEndianBytes(tx.outputs[i].amount, 4));

      // String scriptKey = getKeyType(outputKeyType, 'SCRIPT');
      // outputData[scriptKey] = tx.outputs[i].scriptPubKey.serialize();

      if (tx.outputs[i].derivationPath != null) {
        String bip32DerivationKeyType =
            getKeyType(outputKeyType, 'BIP32_DERIVATION');

        if (wallet is SingleSignatureWalletBase) {
          String publicKey = singleSignatureWallet.keyStore.getPublicKey(
              WalletUtility.getAccountIndexFromDerivationPath(
                  tx.changeAddressDerivationPath!),
              isChange: WalletUtility.isChangeFromDerivationPath(
                  tx.changeAddressDerivationPath!));
          String fingerPrint = singleSignatureWallet.keyStore.masterFingerprint;

          outputData[bip32DerivationKeyType + publicKey] = fingerPrint +
              Codec.encodeHex(
                  _serializeDerivationPath(tx.changeAddressDerivationPath!));
        } else if (wallet is MultisignatureWalletBase) {
          if (wallet.addressType == AddressType.p2wsh) {
            outputData[getKeyType(outputKeyType, 'WITNESS_SCRIPT')] =
                multisignatureWallet
                    .getWitnessScript(tx.changeAddressDerivationPath!);
          }
          for (KeyStore keyStore in multisignatureWallet.keyStoreList) {
            String publicKey = keyStore.getPublicKey(
                WalletUtility.getAccountIndexFromDerivationPath(
                    tx.changeAddressDerivationPath!),
                isChange: WalletUtility.isChangeFromDerivationPath(
                    tx.changeAddressDerivationPath!));

            String fingerPrint = keyStore.masterFingerprint;
            outputData[bip32DerivationKeyType + publicKey] = fingerPrint +
                Codec.encodeHex(
                    _serializeDerivationPath(tx.changeAddressDerivationPath!));
          }
        } else if (wallet is TaprootWalletBase) {
          final String derivationPath = tx.outputs[i].derivationPath!;
          final int addressIndex =
              WalletUtility.getAccountIndexFromDerivationPath(derivationPath);
          final bool isChange =
              WalletUtility.isChangeFromDerivationPath(derivationPath);
          final Map<String, KeyStore> keyStoresByPublicKey =
              <String, KeyStore>{};
          final Map<String, List<String>> leafHashesByPublicKey =
              <String, List<String>>{};

          for (KeyStore keyStore in taprootWallet.keyStoreList) {
            final String xOnlyPublicKey = keyStore.getPublicKey(addressIndex,
                isChange: isChange, isXOnly: true);
            keyStoresByPublicKey[xOnlyPublicKey] = keyStore;
            leafHashesByPublicKey.putIfAbsent(xOnlyPublicKey, () => <String>[]);
          }

          for (final Policy policy in taprootWallet.policyList) {
            final String leafHash = Codec.encodeHex(
                policy.getTapleafHash(addressIndex, isChange: isChange));
            for (final KeyStore keyStore in policy.keyStoreList) {
              final String xOnlyPublicKey = keyStore.getPublicKey(addressIndex,
                  isChange: isChange, isXOnly: true);
              keyStoresByPublicKey[xOnlyPublicKey] = keyStore;
              leafHashesByPublicKey
                  .putIfAbsent(xOnlyPublicKey, () => <String>[])
                  .add(leafHash);
            }
          }

          final String tapBip32DerivationKeyType =
              getKeyType(outputKeyType, 'TAP_BIP32_DERIVATION');
          for (final MapEntry<String, KeyStore> entry
              in keyStoresByPublicKey.entries) {
            final List<String> leafHashes = leafHashesByPublicKey[entry.key]!;
            outputData[tapBip32DerivationKeyType + entry.key] =
                '${Codec.encodeHex(Codec.encodeVariableInteger(leafHashes.length))}'
                '${leafHashes.join()}'
                '${entry.value.masterFingerprint}'
                '${Codec.encodeHex(_serializeDerivationPath(derivationPath))}';
          }
        }
      }

      psbtData["outputs"].add(outputData);
    }

    Psbt psbt = Psbt(psbtData);

    //check input amount is enough
    // int totalInputAmount = 0;
    // for (PsbtInput input in psbt.inputs) {
    //   totalInputAmount += input.witnessUtxo!.amount;
    // }
    // int totalOutputAmount = 0;
    // for (PsbtOutput output in psbt.outputs) {
    //   totalOutputAmount += output.outAmount!;
    // }
    // if (totalOutputAmount > totalInputAmount) {
    //   throw Exception('Not enough input amount');
    // }

    return psbt;
  }

  /// Creates a PSBT from a decoded global, input, and output key map.
  factory Psbt.fromMap(Map<String, dynamic> keyMap) {
    return Psbt(keyMap);
  }

  static ({Map<String, String> map, int offset}) _parseMap(
      Uint8List bytes, int offset) {
    final Map<String, String> result = {};
    while (true) {
      final int keyLen = Codec.decodeVariableInteger(bytes, offset);
      offset += Codec.getVariableIntegerLength(bytes, offset);
      if (keyLen == 0) {
        return (map: result, offset: offset);
      }
      if (keyLen > bytes.length - offset) {
        throw const FormatException('PSBT key exceeds remaining data.');
      }
      final Uint8List key = bytes.sublist(offset, offset + keyLen);
      offset += keyLen;

      final int valueLen = Codec.decodeVariableInteger(bytes, offset);
      offset += Codec.getVariableIntegerLength(bytes, offset);
      if (valueLen > bytes.length - offset) {
        throw const FormatException('PSBT value exceeds remaining data.');
      }
      final Uint8List value = bytes.sublist(offset, offset + valueLen);
      offset += valueLen;

      final String encodedKey = Codec.encodeHex(key);
      if (result.containsKey(encodedKey)) {
        throw const FormatException('PSBT map contains a duplicate key.');
      }
      result[encodedKey] = Codec.encodeHex(value);
    }
  }

  /// Parse a PSBT from a base64 string.
  factory Psbt.parse(String psbtBase64) {
    int offset = 0;

    Uint8List psbtBytes = base64Decode(psbtBase64);
    if (psbtBytes.length < 5) {
      throw const FormatException('Truncated PSBT header.');
    }
    final version = psbtBytes.sublist(0, 5);
    if (version[0] != 0x70 ||
        version[1] != 0x73 ||
        version[2] != 0x62 ||
        version[3] != 0x74 ||
        version[4] != 0xff) {
      throw const FormatException('Invalid PSBT magic bytes.');
    }
    offset += 5;

    Map<String, dynamic> psbtData = {"global": {}, "inputs": [], "outputs": []};

    // Global
    final globalResult = _parseMap(psbtBytes, offset);
    offset = globalResult.offset;
    psbtData["global"] = globalResult.map;

    // Inputs
    if (psbtData["global"]["00"] == null) {
      throw const FormatException('PSBT is missing the unsigned transaction.');
    }
    Transaction globalTx =
        Transaction.parseUnsignedTransaction(psbtData["global"]["00"]);

    for (int i = 0; i < globalTx.inputs.length; i++) {
      final inputResult = _parseMap(psbtBytes, offset);
      offset = inputResult.offset;
      psbtData["inputs"].add(inputResult.map);
    }

    // Outputs
    for (int i = 0; i < globalTx.outputs.length; i++) {
      final outputResult = _parseMap(psbtBytes, offset);
      offset = outputResult.offset;
      psbtData["outputs"].add(outputResult.map);
    }

    if (psbtBytes.sublist(offset).any((byte) => byte != 0x00)) {
      throw const FormatException('Unexpected trailing data after PSBT maps.');
    }

    return Psbt(psbtData);
  }

  /// Returns the MuSig2 aggregated public nonce for the input at [inputIndex].
  String getAggregatedPublicNonce(int inputIndex) {
    return inputs[inputIndex].getAggregatedPublicNonce();
  }

  static List<String> _parseScriptWitness(String witnessHex) {
    Uint8List witnessBytes = Codec.decodeHex(witnessHex);
    int offset = 0;
    int numItems = Codec.decodeVariableInteger(witnessBytes, offset);
    offset += Codec.getVariableIntegerLength(witnessBytes, offset);

    List<String> witnessList = [];
    for (int j = 0; j < numItems; j++) {
      int itemLen = Codec.decodeVariableInteger(witnessBytes, offset);
      offset += Codec.getVariableIntegerLength(witnessBytes, offset);
      if (itemLen == 0) {
        witnessList.add('00');
      } else {
        if (itemLen > witnessBytes.length - offset) {
          throw const FormatException('Witness item exceeds remaining data.');
        }
        witnessList.add(
            Codec.encodeHex(witnessBytes.sublist(offset, offset + itemLen)));
        offset += itemLen;
      }
    }
    if (offset != witnessBytes.length) {
      throw const FormatException('Unexpected trailing witness data.');
    }
    return witnessList;
  }

  /// @nodoc
  static String getKeyType(Map<int, String> keyTypeMap, String typeName) {
    for (int key in keyTypeMap.keys) {
      if (keyTypeMap[key] == typeName) {
        return Converter.decToHexWithPadding(key, 2);
      }
    }
    throw Exception('Invalid Key Type');
  }

  /// @nodoc
  static Uint8List _serializeDerivationPath(String derivationPath) {
    final path = derivationPath.split('/').sublist(1).map((e) {
      if (e.contains('\'')) {
        return int.parse(e.replaceAll('\'', '')) + 0x80000000;
      } else {
        return int.parse(e);
      }
    }).toList();

    List<int> serializedPath = [];

    for (var index in path) {
      serializedPath.addAll(Converter.intToLittleEndianBytes(index, 4));
    }
    return Uint8List.fromList(serializedPath);
  }

  /// Finalizes every signed input that is not finalized yet and returns this
  /// PSBT, following the BIP 174 Input Finalizer role.
  ///
  /// P2WPKH inputs and P2WSH multisig inputs are supported. Each signature is
  /// verified first, and the final witness replaces the partial signatures,
  /// sighash type and witness script. Bip32 derivations are cleared too
  /// unless [keepDerivations] is set. Inputs that are already finalized,
  /// such as a payjoin counterparty's, are left untouched.
  ///
  /// Keep derivations on a payjoin sender's Original: the sender restores
  /// them from the Original into the receiver's proposal so the wallet can
  /// recognise and sign its own inputs again.
  ///
  /// Throws, leaving the PSBT unchanged, when an input lacks signatures or
  /// metadata or carries an invalid signature. Throws [UnsupportedError] for
  /// Taproot inputs.
  Psbt finalizeInputs({bool keepDerivations = false}) {
    final Map<int, List<String>> witnesses = {};
    for (int inputIndex = 0; inputIndex < inputs.length; inputIndex++) {
      if (!inputs[inputIndex].isFinalized) {
        witnesses[inputIndex] = _finalWitness(inputIndex);
      }
    }

    for (final MapEntry<int, List<String>> entry in witnesses.entries) {
      final PsbtInput input = inputs[entry.key];
      final Map<String, dynamic> inputMap = psbtMap["inputs"][entry.key];
      final String serializedWitness = _serializeScriptWitness(entry.value);
      inputMap.removeWhere((key, _) =>
          key.startsWith('02') ||
          key == '03' ||
          key == '04' ||
          key == '05' ||
          (!keepDerivations && key.startsWith('06')));
      inputMap['08'] = serializedWitness;

      input.partialSig = [];
      input.sighashType = null;
      input.witnessScript = null;
      if (!keepDerivations) {
        input.bip32Derivation = null;
      }
      input.finalScriptWitness = _parseScriptWitness(serializedWitness);
    }
    return this;
  }

  List<String> _finalWitness(int inputIndex) {
    final PsbtInput input = inputs[inputIndex];
    final TransactionOutput? witnessUtxo = input.witnessUtxo;
    if (witnessUtxo == null) {
      throw PsbtException(
          PsbtErrorCode.missingMetadata, 'Input is missing its witness UTXO.',
          inputIndex: inputIndex);
    }
    final ScriptPublicKey scriptPubKey = witnessUtxo.scriptPubKey;
    if (scriptPubKey.isP2tr()) {
      throw UnsupportedError('Taproot inputs cannot be finalized yet.');
    }
    final List<Signature> signatures = input.partialSig ?? <Signature>[];

    if (scriptPubKey.isP2wpkh()) {
      final String sigHash = unsignedTransaction!
          .getSigHash(inputIndex, witnessUtxo, AddressType.p2wpkh);
      final String scriptHash =
          Codec.encodeHex(scriptPubKey.commands[1] as Uint8List);
      final Signature? signature = signatures
          .where((signature) =>
              Codec.encodeHex(Hash.sha160fromHex(signature.publicKey)) ==
              scriptHash)
          .firstOrNull;
      if (signature == null) {
        throw PsbtException(PsbtErrorCode.insufficientSignatures,
            'Input does not have a signature for its key.',
            inputIndex: inputIndex);
      }
      _verifyEcdsaSignature(sigHash, signature, inputIndex);
      return [signature.signature, signature.publicKey];
    }

    if (scriptPubKey.isP2wsh()) {
      final MultisignatureScript? witnessScript = input.witnessScript;
      if (witnessScript == null) {
        throw PsbtException(PsbtErrorCode.missingMetadata,
            'Input is missing its witness script.',
            inputIndex: inputIndex);
      }
      final String rawWitnessScript = witnessScript.rawSerialize();
      if ('0020${Hash.sha256fromHex(rawWitnessScript)}' !=
          scriptPubKey.rawSerialize()) {
        throw PsbtException(PsbtErrorCode.utxoMismatch,
            'Input witness UTXO does not commit to the witness script.',
            inputIndex: inputIndex);
      }
      final String sigHash = unsignedTransaction!.getSigHash(
          inputIndex, witnessUtxo, AddressType.p2wsh,
          witnessScript: rawWitnessScript);
      final Map<String, Signature> signatureByKey = {
        for (final Signature signature in signatures)
          signature.publicKey: signature
      };
      // OP_CHECKMULTISIG matches signatures against keys in script order.
      final List<Signature> ordered = witnessScript
          .getPublicKeys()
          .map((key) => signatureByKey[Codec.encodeHex(key)])
          .nonNulls
          .take(witnessScript.getRequiredSignature())
          .toList();
      if (ordered.length < witnessScript.getRequiredSignature()) {
        throw PsbtException(PsbtErrorCode.insufficientSignatures,
            'Input does not have enough signatures.',
            inputIndex: inputIndex);
      }
      for (final Signature signature in ordered) {
        _verifyEcdsaSignature(sigHash, signature, inputIndex);
      }
      return [
        // OP_CHECKMULTISIG pops one extra stack item, which must be empty.
        '',
        ...ordered.map((signature) => signature.signature),
        rawWitnessScript,
      ];
    }

    throw UnsupportedError('Only P2WPKH and P2WSH inputs can be finalized.');
  }

  static void _verifyEcdsaSignature(
      String sigHash, Signature signature, int inputIndex) {
    final Uint8List encoded = Codec.decodeHex(signature.signature);
    // [sigHash] is a SIGHASH_ALL digest, so only a SIGHASH_ALL signature can
    // verify against it.
    if (encoded.isEmpty ||
        encoded.last != 0x01 ||
        !Ecc.verifyEcdsa(
            Codec.decodeHex(sigHash),
            Codec.decodeHex(signature.publicKey),
            Converter.derToRawSignature(encoded))) {
      throw PsbtException(PsbtErrorCode.invalidSignature,
          'Input contains an invalid signature.',
          inputIndex: inputIndex);
    }
  }

  static String _serializeScriptWitness(List<String> items) {
    final List<int> bytes = [...Codec.encodeVariableInteger(items.length)];
    for (final String item in items) {
      final Uint8List itemBytes = Codec.decodeHex(item);
      bytes
        ..addAll(Codec.encodeVariableInteger(itemBytes.length))
        ..addAll(itemBytes);
    }
    return Codec.encodeHex(Uint8List.fromList(bytes));
  }

  /// Get the transaction if all inputs are signed.
  ///
  /// [addressType] is the type of the inputs this PSBT signs with partial
  /// signatures.
  ///
  /// By default every input must carry the partial signatures of this PSBT's
  /// signers, so a finalized input without them is rejected. With
  /// [allowFinalizedInputs], an input that is already finalized, including a
  /// payjoin counterparty's of any type, is copied from its final scriptSig
  /// and witness instead. Those signatures are verified for P2WPKH, P2WSH and
  /// Taproot key-path prevouts; other finalized inputs are copied unverified,
  /// so the caller is trusting whoever finalized them.
  Transaction getSignedTransaction(AddressType addressType,
      {bool allowFinalizedInputs = false}) {
    Transaction signedTransaction =
        Transaction.parseUnsignedTransaction(unsignedTransaction!.serialize());
    signedTransaction._isSegwit = addressType.isSegwit;
    //p2wsh multisig
    if (addressType == AddressType.p2wsh) {
      for (int i = 0; i < inputs.length; i++) {
        if (allowFinalizedInputs && inputs[i].isFinalized) {
          _setFinalizedInput(signedTransaction, i);
          continue;
        }
        if (inputs[i].totalSigner < inputs[i].requiredSignature) {
          throw PsbtException(PsbtErrorCode.insufficientSignatures,
              'Input does not have enough signatures.',
              inputIndex: i);
        }
        signedTransaction.inputs[i].setSignature(
            addressType, inputs[i].partialSig!,
            witnessScript: inputs[i].witnessScript);

        if (inputs[i].witnessUtxo == null) {
          continue;
        }

        if (signedTransaction.validateEcdsa(i, inputs[i].witnessUtxo!,
            witnessScript: inputs[i].witnessScript!.rawSerialize())) {
          continue;
        } else {
          throw PsbtException(PsbtErrorCode.invalidSignature,
              'Input contains invalid signatures.',
              inputIndex: i);
        }
      }
      //p2wpkh single signature
    } else if (addressType == AddressType.p2wpkh) {
      for (int i = 0; i < inputs.length; i++) {
        // ignore: prefer_is_empty
        if (inputs[i].partialSig != null && inputs[i].partialSig?.length != 0) {
          signedTransaction.inputs[i]
              .setSignature(addressType, inputs[i].partialSig!);
          if (inputs[i].witnessUtxo == null) {
            continue;
          }
          if (signedTransaction.validateEcdsa(i, inputs[i].witnessUtxo!)) {
            continue;
          } else {
            throw PsbtException(PsbtErrorCode.invalidSignature,
                'Input contains an invalid signature.',
                inputIndex: i);
          }
        } else if (allowFinalizedInputs && inputs[i].isFinalized) {
          _setFinalizedInput(signedTransaction, i);
        } else {
          throw PsbtException(PsbtErrorCode.insufficientSignatures,
              'Input does not have enough signatures.',
              inputIndex: i);
        }
      }
    } else if (addressType == AddressType.p2tr) {
      List<TransactionOutput> utxoList = [];
      for (int i = 0; i < inputs.length; i++) {
        final TransactionOutput? witnessUtxo = inputs[i].witnessUtxo;
        if (witnessUtxo == null) {
          throw PsbtException(PsbtErrorCode.missingMetadata,
              'Input is missing its witness UTXO.',
              inputIndex: i);
        }
        utxoList.add(witnessUtxo);
      }
      bool everyInputVerified = true;
      for (int i = 0; i < inputs.length; i++) {
        if (allowFinalizedInputs && inputs[i].isFinalized) {
          everyInputVerified &= _setFinalizedInput(signedTransaction, i);
        } else if (inputs[i].tapScriptSig != null &&
            inputs[i].tapScriptSig!.isNotEmpty) {
          //Script path spending
          for (final Signature signature in inputs[i].tapScriptSig!) {
            _validateTaprootSignatureEncoding(inputs[i], signature.signature);
          }
          signedTransaction.inputs[i].setTaprootScriptPathSpendingSignature(
              _buildTapScriptWitness(inputs[i], i),
              // Witness must contain raw tapscript bytes (no length prefix).
              inputs[i].tapLeafScript!.rawSerialize(),
              inputs[i].controlBlock!);
        } else if (inputs[i].tapScriptSig == null &&
            inputs[i].muSig2AggregatedPublicKey == null) {
          // key path spending
          final String? tapKeySig = inputs[i].tapKeySig;
          if (tapKeySig == null) {
            throw PsbtException(PsbtErrorCode.insufficientSignatures,
                'Input is missing its Taproot key-path signature.',
                inputIndex: i);
          }
          _validateTaprootSignatureEncoding(inputs[i], tapKeySig);
          signedTransaction.inputs[i]
              .setTaprootKeyPathSpendingSignature(tapKeySig);
          if (signedTransaction.validateSchnorr(i, utxoList)) {
            continue;
          } else {
            throw PsbtException(PsbtErrorCode.invalidSignature,
                'Input contains an invalid Taproot signature.',
                inputIndex: i);
          }
        } else if (inputs[i].tapScriptSig == null &&
            inputs[i].muSig2AggregatedPublicKey != null) {
          //MuSig2
          if (inputs[i].totalSigner < inputs[i].requiredSignature) {
            throw PsbtException(PsbtErrorCode.insufficientSignatures,
                'Input does not have enough MuSig2 partial signatures.',
                inputIndex: i);
          }

          Uint8List aggregatedPubKey =
              Codec.decodeHex(inputs[i].muSig2AggregatedPublicKey!);
          Uint8List aggregatedPubNonce =
              Codec.decodeHex(inputs[i].getAggregatedPublicNonce());
          Uint8List message = Codec.decodeHex(
              signedTransaction.getTaprootSigHash(i, utxoList,
                  hashType: inputs[i].taprootSighashType));

          SessionContext sessionContext = SessionContext(
            inputs[i]
                .muSig2ParticipantPubkeys!
                .map((e) => Codec.decodeHex(e))
                .toList(),
            aggregatedPubNonce,
            aggregatedPubKey,
            message,
            merkleRoot: (inputs[i].tapMerkleRoot != null &&
                    inputs[i].tapMerkleRoot!.isNotEmpty)
                ? Codec.decodeHex(inputs[i].tapMerkleRoot!)
                : null,
            applyTaprootTweak: true,
          );

          Uint8List aggregatedSignature = Ecc.getAggregatedSignatureForMuSig2(
              sessionContext, inputs[i].muSig2PartialSigs!);
          if (Ecc.verifySchnorr(
              message,
              Ecc.getEncoded(sessionContext.aggregateQ, true).sublist(1),
              aggregatedSignature)) {
            signedTransaction.inputs[i].setTaprootKeyPathSpendingSignature(
                Codec.encodeHex(inputs[i].taprootSighashType == 0
                    ? aggregatedSignature
                    : Uint8List.fromList([
                        ...aggregatedSignature,
                        inputs[i].taprootSighashType
                      ])));
          } else {
            throw PsbtException(PsbtErrorCode.invalidSignature,
                'Input contains invalid MuSig2 signatures.',
                inputIndex: i);
          }
        }
      }
      // validateSpend checks every input, so it runs only when no finalized
      // input was copied unverified.
      if (everyInputVerified && !signedTransaction.validateSpend(utxoList)) {
        throw PsbtException(PsbtErrorCode.invalidTransaction,
            'Finalized PSBT produced an invalid transaction.');
      }
    } else {
      throw Exception('Unsupported Address Type');
    }
    //Validate signedTransaction
    return signedTransaction;
  }

  /// Copies a finalized input's scriptSig and witness into [transaction] and
  /// verifies them where this library can. Returns whether it verified them.
  ///
  /// Only a signature proven invalid throws. Anything this library cannot
  /// check is copied unverified: a finalized input's signature only decides
  /// whether the transaction is valid, never what our own signatures commit
  /// to, so an invalid one only makes the transaction fail to broadcast.
  bool _setFinalizedInput(Transaction transaction, int inputIndex) {
    final PsbtInput input = inputs[inputIndex];
    final TransactionInput txInput = transaction.inputs[inputIndex];
    final String? finalScriptSig = input.finalScriptSig;
    if (finalScriptSig != null && finalScriptSig.isNotEmpty) {
      final int length = finalScriptSig.length ~/ 2;
      txInput.scriptSig = ScriptSignature.parse(
          Codec.encodeHex(Codec.encodeVariableInteger(length)) +
              finalScriptSig);
    }
    txInput.witnessList = List<String>.from(input.finalScriptWitness ?? []);

    final TransactionOutput? witnessUtxo = input.witnessUtxo;
    if (witnessUtxo == null ||
        !_canVerifyWitness(witnessUtxo.scriptPubKey, txInput.witnessList)) {
      return false;
    }
    final bool isValid;
    if (witnessUtxo.scriptPubKey.isP2tr()) {
      final List<TransactionOutput> utxoList = [];
      for (int i = 0; i < inputs.length; i++) {
        final TransactionOutput? utxo = inputs[i].witnessUtxo;
        if (utxo == null) {
          // BIP 341 signature hashes commit to every prevout.
          throw PsbtException(PsbtErrorCode.missingMetadata,
              'Input is missing its witness UTXO.',
              inputIndex: i);
        }
        utxoList.add(utxo);
      }
      try {
        isValid = transaction.validateSchnorr(inputIndex, utxoList);
      } on FormatException catch (e) {
        throw PsbtException(PsbtErrorCode.invalidSignature,
            'Input contains an invalid finalized signature.',
            inputIndex: inputIndex, cause: e);
      }
    } else {
      isValid = transaction.validateEcdsa(inputIndex, witnessUtxo);
    }
    if (!isValid) {
      throw PsbtException(PsbtErrorCode.invalidSignature,
          'Input contains an invalid finalized signature.',
          inputIndex: inputIndex);
    }
    return true;
  }

  /// Whether this library can check [witness] spending [script]: P2WPKH and
  /// k-of-n CHECKMULTISIG P2WSH signed with SIGHASH_ALL, and a Taproot key
  /// path signed with the default sighash or ALL. Those are the only cases
  /// [Transaction.validateEcdsa] and [Transaction.validateSchnorr] compute.
  static bool _canVerifyWitness(ScriptPublicKey script, List<String> witness) {
    bool isSighashAll(String signature) =>
        signature.length > 2 && signature.toLowerCase().endsWith('01');

    if (script.isP2wpkh()) {
      return witness.length == 2 && isSighashAll(witness.first);
    }
    if (script.isP2wsh()) {
      return _isMultisigWitness(witness) &&
          witness.sublist(1, witness.length - 1).every(isSighashAll);
    }
    if (script.isP2tr()) {
      // A single item is a key-path spend without an annex: 64 bytes for
      // the default sighash, 65 with the sighash byte appended.
      return witness.length == 1 &&
          (witness.first.length == 128 ||
              (witness.first.length == 130 && isSighashAll(witness.first)));
    }
    return false;
  }

  /// Whether [witness] spends a k-of-n CHECKMULTISIG witness script, the only
  /// P2WSH layout [Transaction.validateEcdsa] understands.
  static bool _isMultisigWitness(List<String> witness) {
    if (witness.length < 3) return false;
    final String script = witness.last.toLowerCase();
    if (script.length < 6) return false;
    bool isSmallNumber(String byte) {
      final int value = int.parse(byte, radix: 16);
      return value >= 0x51 && value <= 0x60;
    }

    return isSmallNumber(script.substring(0, 2)) &&
        isSmallNumber(script.substring(script.length - 4, script.length - 2)) &&
        script.endsWith('ae');
  }

  /// Verifies [signature] for [publicKey] against the selected input sighash.
  ///
  /// ECDSA is used for SegWit v0 inputs and Schnorr for Taproot inputs.
  bool validateSignature(int inputIndex, String signature, String publicKey) {
    String sigHash = _getSigHash(inputIndex);
    late bool isValid;
    if (addressType == null) {
      throw Exception('Address type is not set');
    }
    if (!addressType!.isTaproot) {
      // ECDSA
      isValid = Ecc.verifyEcdsa(
          Codec.decodeHex(sigHash),
          Codec.decodeHex(publicKey),
          Converter.derToRawSignature(Codec.decodeHex(signature)));
    } else {
      final Uint8List signatureBytes =
          _validateTaprootSignatureEncoding(inputs[inputIndex], signature);
      isValid = Ecc.verifySchnorr(
          Codec.decodeHex(sigHash), Codec.decodeHex(publicKey), signatureBytes);
    }
    return isValid;
  }

  /// Signature items of a script-path witness, in stack order.
  ///
  /// A `multi_a` leaf checks its keys in script order and each check pops one
  /// item, so the stack is built in reverse key order with an empty item for
  /// every key that did not sign. Every other leaf spends with one signature.
  static List<String> _buildTapScriptWitness(PsbtInput input, int inputIndex) {
    final List<Signature> signatures = input.tapScriptSig ?? <Signature>[];
    final List<Uint8List>? publicKeys =
        MultisignaturePolicy.getPublicKeysFromScript(input.tapLeafScript!);

    if (publicKeys == null) {
      if (signatures.isEmpty) {
        throw PsbtException(PsbtErrorCode.insufficientSignatures,
            'Input does not have enough signatures.',
            inputIndex: inputIndex);
      }
      return [signatures.first.signature];
    }

    final Map<String, String> signatureByPublicKey = <String, String>{
      for (final Signature signature in signatures)
        signature.publicKey: signature.signature
    };

    final List<String> witness = publicKeys
        .map((publicKey) => signatureByPublicKey[Codec.encodeHex(publicKey)])
        .map((signature) => signature ?? '')
        .toList()
        .reversed
        .toList();

    final int signedCount =
        witness.where((signature) => signature.isNotEmpty).length;
    if (signedCount < input.requiredSignature) {
      throw PsbtException(PsbtErrorCode.insufficientSignatures,
          'Input does not have enough signatures.',
          inputIndex: inputIndex);
    }

    return witness;
  }

  static Uint8List _validateTaprootSignatureEncoding(
      PsbtInput input, String signatureHex) {
    final Uint8List signature = Codec.decodeHex(signatureHex);
    final int encodedHashType;
    if (signature.length == 64) {
      encodedHashType = 0x00;
    } else if (signature.length == 65 && signature.last != 0x00) {
      encodedHashType = signature.last;
    } else {
      throw FormatException('Invalid Taproot signature encoding.');
    }
    if (encodedHashType != input.taprootSighashType) {
      throw FormatException(
          'Taproot signature sighash type does not match PSBT input.');
    }
    return signature.length == 65 ? signature.sublist(0, 64) : signature;
  }

  String _getSigHash(int inputIndex) {
    if (addressType == null) {
      throw Exception('Address type is not set');
    }

    late String sigHash;
    PsbtInput psbtInput = inputs[inputIndex];
    if (!addressType!.isTaproot) {
      // ECDSA
      TransactionOutput utxo = psbtInput.witnessUtxo!;
      if (addressType == AddressType.p2wsh) {
        String? witnessScript = psbtInput.witnessScript!.rawSerialize();
        sigHash = unsignedTransaction!.getSigHash(
            inputIndex, utxo, addressType!,
            witnessScript: witnessScript);
      } else {
        sigHash =
            unsignedTransaction!.getSigHash(inputIndex, utxo, addressType!);
      }
    } else {
      // Taproot
      List<TransactionOutput> utxoList = [];
      for (int j = 0; j < unsignedTransaction!.inputs.length; j++) {
        utxoList.add(inputs[j].witnessUtxo!);
      }
      sigHash = unsignedTransaction!.getTaprootSigHash(inputIndex, utxoList,
          hashType: psbtInput.taprootSighashType);
    }
    return sigHash;
  }

  /// Returns whether an input contains a signature belonging to [keyStore].
  ///
  /// Set [isKeyPathSpending] to inspect Taproot key-path signatures instead of
  /// script-path signatures.
  bool isSigned(KeyStore keyStore, {isKeyPathSpending = false}) {
    for (PsbtInput input in inputs) {
      for (DerivationPath path in input.derivationPathList) {
        if (keyStore.masterFingerprint == path.masterFingerprint) {
          if (isKeyPathSpending) {
            return (input.tapKeySig != null);
          } else {
            String publicKey = keyStore.getPublicKey(
                WalletUtility.getAccountIndexFromDerivationPath(path.path),
                isChange: WalletUtility.isChangeFromDerivationPath(path.path),
                isXOnly: addressType!.isTaproot);
            // if (!input.signatureList
            //     .any((element) => element.publicKey == publicKey)) {
            //   return false;
            // }
            if (!addressType!.isTaproot) {
              if (input.signatureList.isEmpty) {
                return false;
              }
              for (Signature signature in input.signatureList) {
                if (signature.publicKey == publicKey) {
                  return true;
                }
              }
              return false;
            } else if (addressType == AddressType.p2tr) {
              if (input.muSig2PartialSigs == null) {
                return false;
              }
              for (Signature signature in input.muSig2PartialSigs!) {
                if (signature.publicKey.contains(publicKey)) {
                  return true;
                }
              }
              return false;
            }
          }
        }
      }
    }
    return false;
  }
}

/// Decoded per-input metadata in a PSBT.
///
/// Fields correspond to the standard PSBT input key types and are populated
/// while parsing or constructing a [Psbt].
///
/// {@category PSBT}
class PsbtInput {
  //Field for Segwit v0
  TransactionOutput? witnessUtxo; //0x01
  List<Signature>? partialSig; //0x02
  List<DerivationPath>? bip32Derivation; //0x03
  MultisignatureScript? witnessScript; //0x05
  String? finalScriptSig; //0x07
  List<String>? finalScriptWitness; //0x08
  int? sighashType; //0x03

  //Field for taproot
  String? internalKey; //0x17
  String? tapKeySig; //0x13(19)
  List<Signature>? tapScriptSig; //0x14(20)
  String? tapLeafHash; //0x16
  Script? tapLeafScript; //0x15
  String? controlBlock; //0x15
  List<DerivationPath>? tapBip32Derivation; //16
  String? tapMerkleRoot; //0x18

  PsbtInput.forKeyPathSpending(this.internalKey, this.witnessUtxo,
      this.tapBip32Derivation, this.tapKeySig,
      {this.tapMerkleRoot});

  String? muSig2AggregatedPublicKey; // 0x1a
  List<String>? muSig2ParticipantPubkeys; // 0x1a
  Map<String, String>? muSig2PubNonces; // 0x1b
  List<Signature>? muSig2PartialSigs; // 0x1c

  PsbtInput.forSegwit(this.witnessUtxo, this.bip32Derivation, this.partialSig,
      {this.witnessScript, this.tapKeySig});

  PsbtInput.forSignatureOnly(this.witnessUtxo, this.partialSig,
      {this.witnessScript});

  PsbtInput.forMuSig2(
      this.internalKey,
      this.witnessUtxo,
      this.tapBip32Derivation,
      this.muSig2AggregatedPublicKey,
      this.muSig2ParticipantPubkeys,
      this.muSig2PubNonces,
      this.muSig2PartialSigs,
      this.tapMerkleRoot);

  PsbtInput.forScriptPathSpending(
      this.internalKey,
      this.witnessUtxo,
      this.tapBip32Derivation,
      this.tapLeafHash,
      this.tapLeafScript,
      this.controlBlock,
      this.tapMerkleRoot);

  /// Whether an Input Finalizer has completed this input's scriptSig or
  /// witness.
  bool get isFinalized =>
      (finalScriptSig?.isNotEmpty ?? false) ||
      (finalScriptWitness?.isNotEmpty ?? false);

  List<DerivationPath> get derivationPathList =>
      bip32Derivation ?? tapBip32Derivation ?? const <DerivationPath>[];
  List<Signature> get signatureList => {
        if (partialSig != null) ...partialSig!,
        if (tapScriptSig != null) ...tapScriptSig!,
        if (tapKeySig != null) ...[Signature(tapKeySig!, '')]
      }.toList();

  int get requiredSignature {
    if (muSig2ParticipantPubkeys != null) {
      return muSig2ParticipantPubkeys!.length;
    } else if (witnessScript != null) {
      return witnessScript!.getRequiredSignature();
    } else if (tapLeafScript != null) {
      // A k-of-n tapscript leaf needs k signatures; every other leaf needs one.
      return MultisignaturePolicy.getRequiredSignatureFromScript(
              tapLeafScript!) ??
          1;
    } else {
      return 1;
    }
  }

  int get totalSigner {
    return derivationPathList.length;
  }

  /// Effective Taproot sighash type used for signing this input.
  ///
  /// This library currently signs SIGHASH_DEFAULT and SIGHASH_ALL only.
  int get taprootSighashType {
    final int type = sighashType ?? 0x00;
    if (type != 0x00 && type != 0x01) {
      throw UnsupportedError(
          'Unsupported Taproot sighash type: 0x${type.toRadixString(16).padLeft(2, '0')}');
    }
    return type;
  }

  int get signedCount {
    if (tapScriptSig != null) {
      return tapScriptSig!.length;
    } else if (partialSig != null) {
      return partialSig!.length;
    }
    return 0;
  }

  void addPartialSig(String signature, String publicKey) {
    // check if the public key is in the bip32 derivation list
    if (bip32Derivation != null) {
      if (!bip32Derivation!.any((element) => element.publicKey == publicKey)) {
        throw PsbtException(PsbtErrorCode.signerMismatch,
            'Public key is not included in the PSBT input.');
      }
    }
    partialSig!.add(Signature(signature, publicKey));
  }

  void addTapKeySig(String signature) {
    tapKeySig = signature;
  }

  void addTapScriptSig(String signature, String publicKey) {
    tapScriptSig ??= [];
    tapScriptSig!.add(Signature(signature, publicKey));
  }

  void addMuSig2PubNonce(String publicKey, String aggregatedPublicKey,
      String sigHash, String publicNonce) {
    muSig2PubNonces ??= {};
    muSig2PubNonces!["$publicKey$aggregatedPublicKey$sigHash"] = publicNonce;
  }

  void addMuSig2PartialSig(
    String signature,
    String publicKey,
    String aggregatedPublicKey,
    String sigHash,
  ) {
    muSig2PartialSigs ??= [];
    muSig2PartialSigs!
        .add(Signature(signature, "$publicKey$aggregatedPublicKey$sigHash"));
  }

  String getAggregatedPublicNonce() {
    // Check if we have any public nonces
    if (muSig2PubNonces == null || muSig2PubNonces!.isEmpty) {
      throw Exception('No MuSig2 public nonces found');
    }

    // Get all public nonces
    List<Uint8List> publicNonces =
        muSig2PubNonces!.values.map((hex) => Codec.decodeHex(hex)).toList();
    // print('publicNonces: ${publicNonces.map((e) => Codec.encodeHex(e))}');

    if (publicNonces.isEmpty) {
      throw Exception('No public nonces found');
    }
    // print(
    //     'aggregatePublicNonce: ${Codec.encodeHex(aggregatePublicNonce(publicNonces))}');
    return Codec.encodeHex(aggregatePublicNonce(publicNonces));
  }

  static Uint8List aggregatePublicNonce(List<Uint8List> publicNonces) {
    if (publicNonces.isEmpty) {
      throw ArgumentError('At least one public nonce required');
    }
    if (publicNonces[0].length != 66) {
      throw ArgumentError('Public nonce #0 must be 66 bytes');
    }

    Uint8List r1 = publicNonces[0].sublist(0, 33);
    Uint8List r2 = publicNonces[0].sublist(33, 66);

    for (int i = 1; i < publicNonces.length; i++) {
      final nonce = publicNonces[i];
      if (nonce.length != 66) {
        throw ArgumentError('Public nonce #$i must be 66 bytes');
      }

      final r1i = nonce.sublist(0, 33);
      final r2i = nonce.sublist(33, 66);

      r1 = Ecc.pointCombine(r1, r1i, true) ?? Uint8List(33);
      r2 = Ecc.pointCombine(r2, r2i, true) ?? Uint8List(33);
    }

    return Uint8List.fromList([...r1, ...r2]);
  }
}

/// Decoded per-output metadata in a PSBT.
///
/// {@category PSBT}
class PsbtOutput {
  final List<DerivationPath> bip32Derivations; //0x02
  final List<DerivationPath> tapBip32Derivations; //0x07
  final int? outAmount; //0x03
  final ScriptPublicKey? outScript; //0x04
  MultisignatureScript? witnessScript; //0x01

  PsbtOutput(
      List<DerivationPath> bip32Derivations, this.outAmount, this.outScript,
      {List<DerivationPath> tapBip32Derivations = const [], this.witnessScript})
      : bip32Derivations = List.unmodifiable(bip32Derivations),
        tapBip32Derivations = List.unmodifiable(tapBip32Derivations);

  String get outAddress => outScript!.getAddress();

  /// Returns whether this output is verified as change for [wallet].
  bool isChange(WalletBase wallet) {
    final List<String> derivationPaths = wallet.addressType.isTaproot
        ? tapBip32Derivations.map((derivation) => derivation.path).toList()
        : bip32Derivations.map((derivation) => derivation.path).toList();
    return isOwnedBy(wallet) &&
        derivationPaths.isNotEmpty &&
        derivationPaths.every(WalletUtility.isChangeFromDerivationPath);
  }

  /// Returns whether this output belongs to [wallet].
  bool isOwnedBy(WalletBase wallet) {
    final List<String> derivationPaths = wallet.addressType.isTaproot
        ? tapBip32Derivations.map((derivation) => derivation.path).toList()
        : bip32Derivations.map((derivation) => derivation.path).toList();
    if (outScript == null || derivationPaths.isEmpty) {
      return false;
    }
    return _derivesAddress(wallet, derivationPaths, outAddress);
  }

  /// Whether one of [derivationPaths] is a receive or change path of
  /// [wallet] whose address is [address].
  static bool _derivesAddress(
      WalletBase wallet, Iterable<String> derivationPaths, String address) {
    for (final String path in derivationPaths) {
      if (!_isWalletAddressPath(wallet, path)) {
        continue;
      }
      try {
        if (wallet.getAddressWithDerivationPath(path) == address) {
          return true;
        }
      } catch (_) {
        continue;
      }
    }
    return false;
  }

  static bool _hasWalletPath(
          WalletBase wallet, Iterable<String> derivationPaths) =>
      derivationPaths.any((path) => _isWalletAddressPath(wallet, path));

  static bool _isWalletAddressPath(WalletBase wallet, String path) {
    final List<String> walletPathSegments = wallet.derivationPath.split('/');
    final List<String> pathSegments = path.split('/');
    final bool isDirectAddressPath = pathSegments.length ==
            walletPathSegments.length + 2 &&
        pathSegments
            .sublist(0, walletPathSegments.length)
            .asMap()
            .entries
            .every((entry) => entry.value == walletPathSegments[entry.key]) &&
        (pathSegments[pathSegments.length - 2] == '0' ||
            pathSegments[pathSegments.length - 2] == '1') &&
        int.tryParse(pathSegments.last) != null;
    return isDirectAddressPath && WalletUtility.validateDerivationPath(path);
  }
}

/// Associates a public key with its master fingerprint and BIP32 path.
///
/// Taproot derivations may additionally contain the leaf hashes for which the
/// key participates in script-path spending.
///
/// {@category PSBT}
class DerivationPath {
  final String _publicKey;
  final String _masterFingerprint;
  final String _path;
  final List<String> _leafHashes;

  DerivationPath(this._publicKey, this._masterFingerprint, this._path,
      {List<String> leafHashes = const []})
      : _leafHashes = List.unmodifiable(leafHashes);

  factory DerivationPath.fromBip32(String publicKey, String value) {
    final Uint8List valueBytes = Codec.decodeHex(value);
    if (valueBytes.length < 4 || (valueBytes.length - 4) % 4 != 0) {
      throw const FormatException('Invalid BIP32_DERIVATION value');
    }

    final String masterFingerprint = Codec.encodeHex(valueBytes.sublist(0, 4));
    final String path = _parsePath(valueBytes.sublist(4));
    return DerivationPath(publicKey, masterFingerprint, path);
  }

  factory DerivationPath.fromTaproot(String xOnlyPublicKey, String value) {
    if (xOnlyPublicKey.length != 64) {
      throw const FormatException(
          'TAP_BIP32_DERIVATION requires a 32-byte X-only key');
    }

    final Uint8List valueBytes = Codec.decodeHex(value);
    if (valueBytes.isEmpty) {
      throw const FormatException('TAP_BIP32_DERIVATION value is empty');
    }

    int offset = Codec.getVariableIntegerLength(valueBytes, 0);
    if (valueBytes.length < offset) {
      throw const FormatException('Invalid TAP_BIP32_DERIVATION CompactSize');
    }
    final int leafHashCount = Codec.decodeVariableInteger(valueBytes, 0);
    final int metadataLength = leafHashCount * 32 + 4;
    if (valueBytes.length < offset + metadataLength ||
        (valueBytes.length - offset - metadataLength) % 4 != 0) {
      throw const FormatException('Invalid TAP_BIP32_DERIVATION value');
    }

    final List<String> leafHashes = <String>[];
    for (int i = 0; i < leafHashCount; i++) {
      leafHashes.add(Codec.encodeHex(valueBytes.sublist(offset, offset + 32)));
      offset += 32;
    }

    final String masterFingerprint =
        Codec.encodeHex(valueBytes.sublist(offset, offset + 4));
    offset += 4;
    final String path = _parsePath(valueBytes.sublist(offset));
    return DerivationPath(xOnlyPublicKey, masterFingerprint, path,
        leafHashes: leafHashes);
  }

  static String _parsePath(Uint8List serializedPath) {
    if (serializedPath.length % 4 != 0) {
      throw const FormatException(
          'Serialized derivation path length must be a multiple of 4');
    }

    final List<String> pathSegments = <String>['m'];
    for (int i = 0; i < serializedPath.length; i += 4) {
      int value = Converter.littleEndianToInt(serializedPath.sublist(i, i + 4));
      if (value & 0x80000000 != 0) {
        value &= ~0x80000000;
        pathSegments.add('$value\'');
      } else {
        pathSegments.add('$value');
      }
    }
    return pathSegments.join('/');
  }

  String get publicKey => _publicKey;
  String get masterFingerprint => _masterFingerprint.toUpperCase();
  String get path => _path;
  List<String> get leafHashes => _leafHashes;
  int get accountIndex {
    return WalletUtility.getAccountIndexFromDerivationPath(_path);
  }

  bool get isChange {
    return WalletUtility.isChangeFromDerivationPath(_path);
  }
}

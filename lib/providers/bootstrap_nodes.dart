import 'package:btox/models/bootstrap_nodes.dart';
import 'package:btox/models/built_in_nodes.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'bootstrap_nodes.g.dart';

/// Default bootstrap nodes bundled with this build of bTox.
@riverpod
BootstrapNodeList bootstrapNodes(Ref ref) => builtInBootstrapNodes;

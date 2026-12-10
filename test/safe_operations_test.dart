import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:cleansweep/core.dart';
import 'package:cleansweep/safe_operations.dart';

void main(){
 late Directory sandbox;
 late Database db;
 late Directory root;
 late Directory quarantine;
 late SafeOperations operations;
 setUp(()async{
  sqfliteFfiInit();
  sandbox=await Directory.systemTemp.createTemp('cleansweep-ops-');
  root=Directory('${sandbox.path}/scan');await root.create();
  quarantine=Directory('${sandbox.path}/app/quarantine');await quarantine.create(recursive:true);
  db=await databaseFactoryFfi.openDatabase('${sandbox.path}/test.sqlite');
  await db.execute('CREATE TABLE quarantine(id INTEGER PRIMARY KEY AUTOINCREMENT, original TEXT NOT NULL, stored TEXT NOT NULL, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, modified TEXT NOT NULL, created TEXT NOT NULL, state TEXT NOT NULL)');
  await db.execute('CREATE TABLE protected_paths(path TEXT PRIMARY KEY, is_directory INTEGER NOT NULL DEFAULT 0)');
  operations=SafeOperations(db,root.path,quarantineDirectory:quarantine.path);
 });
 tearDown(()async{await db.close();if(await sandbox.exists())await sandbox.delete(recursive:true);});
 Future<FoundFile> makeCandidate(String path)async{
  final file=File(path);await file.parent.create(recursive:true);await file.writeAsString('synthetic disposable temp payload');
  final stat=await file.stat();return FoundFile(file,stat.size,Safety.green,'Cache','test candidate',stat.modified);
 }
 test('quarantine requires explicit confirmation and preserves source',()async{
  final candidate=await makeCandidate('${root.path}/.cache/sample.tmp');
  await expectLater(operations.quarantine([candidate],confirmed:false),throwsA(isA<StateError>()));
  expect(await candidate.file.exists(),isTrue);
 });
 test('confirmed quarantine verifies integrity and restore restores content',()async{
  final candidate=await makeCandidate('${root.path}/.cache/sample.tmp');
  expect(await operations.quarantine([candidate],confirmed:true),1);
  expect(await candidate.file.exists(),isFalse);
  final rows=await operations.quarantineEntries();expect(rows.single['state'],'quarantined');
  final stored=File(rows.single['stored'] as String);expect(await digest(stored),rows.single['sha256']);
  await operations.restore((rows.single['id'] as num).toInt());
  expect(await candidate.file.readAsString(),'synthetic disposable temp payload');
  expect((await operations.quarantineEntries()).single['state'],'restored');
 });
 test('restore conflict never overwrites existing destination',()async{
  final candidate=await makeCandidate('${root.path}/.cache/sample.tmp');
  await operations.quarantine([candidate],confirmed:true);
  await candidate.file.writeAsString('keep this conflicting user file');
  final row=(await operations.quarantineEntries()).single;
  await expectLater(operations.restore((row['id'] as num).toInt()),throwsA(isA<StateError>()));
  expect(await candidate.file.readAsString(),'keep this conflicting user file');
 });
 test('manually protected paths cannot be quarantined',()async{
  final candidate=await makeCandidate('${root.path}/.cache/sample.tmp');
  await operations.protectPath(candidate.path);
  await expectLater(operations.quarantine([candidate],confirmed:true),throwsA(isA<StateError>()));
  expect(await candidate.file.exists(),isTrue);
 });
 test('paths outside scan root and non-GREEN classifications are rejected',()async{
  final outside=await makeCandidate('${sandbox.path}/outside/.cache/external.tmp');
  await expectLater(operations.quarantine([outside],confirmed:true),throwsA(isA<StateError>()));
  final yellow=FoundFile(outside.file,outside.size,Safety.yellow,'Academic','review',outside.modified);
  await expectLater(operations.quarantine([yellow],confirmed:true),throwsA(isA<StateError>()));
  expect(await outside.file.exists(),isTrue);
 });
 test('restore refuses a tampered quarantine copy',()async{
  final candidate=await makeCandidate('${root.path}/.cache/sample.tmp');await operations.quarantine([candidate],confirmed:true);
  final row=(await operations.quarantineEntries()).single;await File(row['stored'] as String).writeAsString('tampered');
  await expectLater(operations.restore((row['id'] as num).toInt()),throwsA(isA<FileSystemException>()));
  expect(await File(row['stored'] as String).exists(),isTrue);
 });
 test('permanent removal requires explicit confirmation and verifies hash',()async{
  final candidate=await makeCandidate('${root.path}/.cache/sample.tmp');await operations.quarantine([candidate],confirmed:true);
  final row=(await operations.quarantineEntries()).single;final id=(row['id'] as num).toInt();
  await expectLater(operations.permanentlyRemove(id,confirmed:false),throwsA(isA<StateError>()));
  final stored=File(row['stored'] as String);expect(await stored.exists(),isTrue);
  await operations.permanentlyRemove(id,confirmed:true);
  expect(await stored.exists(),isFalse);
 });
}

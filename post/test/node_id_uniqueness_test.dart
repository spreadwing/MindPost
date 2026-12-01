import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindpost/models/api_collection.dart';
import 'package:mindpost/models/api_request.dart';
import 'package:mindpost/models/s3_sync_config.dart';
import 'package:mindpost/models/workspace.dart';
import 'package:mindpost/services/storage_service.dart';
import 'package:mindpost/ui/widgets/api_tree_view.dart';
import 'package:path/path.dart' as p;

void main() {
  group('ApiRequest.duplicate 唯一性测试', () {
    test('复制请求生成全新 ID 且对列表字段执行深拷贝', () {
      final original = ApiRequest(
        id: 'req-origin-1',
        name: 'saveFolderRelationLi',
        collectionId: 'col-1',
        method: HttpMethod.post,
        url: '{{baseUrl}}/save',
        headers: [KeyValueItem(key: 'X-Token', value: 'abc')],
        params: [KeyValueItem(key: 'page', value: '1')],
        formDataFields: [KeyValueItem(key: 'file', value: 'a.txt', type: 'file')],
      );

      final defaultCopy = original.duplicate();
      expect(defaultCopy.id, isNot(equals(original.id)));
      expect(defaultCopy.id.trim(), isNotEmpty);
      expect(defaultCopy.name, 'saveFolderRelationLi - 副本');
      expect(defaultCopy.collectionId, original.collectionId);
      expect(defaultCopy.method, original.method);
      expect(defaultCopy.url, original.url);

      // 验证深拷贝隔离
      defaultCopy.headers.first.value = 'changed';
      defaultCopy.params.first.value = '2';
      defaultCopy.formDataFields.first.value = 'b.txt';
      expect(original.headers.first.value, 'abc');
      expect(original.params.first.value, '1');
      expect(original.formDataFields.first.value, 'a.txt');

      // 验证自定义名称与空白名称处理
      final namedCopy = original.duplicate(name: '  自定义副本名称  ');
      expect(namedCopy.id, isNot(equals(original.id)));
      expect(namedCopy.id, isNot(equals(defaultCopy.id)));
      expect(namedCopy.name, '自定义副本名称');

      final blankNameCopy = original.duplicate(name: '   ');
      expect(blankNameCopy.name, 'saveFolderRelationLi - 副本');
    });
  });

  group('Workspace 重复节点 ID 自动修复与持久化测试', () {
    test('StorageService.loadWorkspace 自动修复重复请求与容器 ID 且保留本地 S3 配置',
        () async {
      final tempDir =
          await Directory.systemTemp.createTemp('mindpost_dup_id_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final mindpostDir = Directory(p.join(tempDir.path, '.mindpost'));
      await mindpostDir.create(recursive: true);

      // 写入独立的 s3_config.json，确保修复回写不会覆盖 S3 凭证
      final localS3 = S3SyncConfig(
        endpoint: 'https://s3.example.com',
        bucket: 'mindpost-bucket',
        accessKeyId: 'ak-local-123',
        secretAccessKey: 'sk-local-456',
      );
      await File(p.join(mindpostDir.path, 's3_config.json')).writeAsString(
        const JsonEncoder.withIndent('  ').convert(localS3.toJson()),
      );

      // 构造包含重复 request id、重复 folder id、重复 collection id 的历史数据
      final rawWorkspace = {
        'id': 'ws-1',
        'name': '测试工作区',
        'collections': [
          {
            'id': 'dup-col-id',
            'name': '集合一',
            'folders': [
              {
                'id': 'dup-folder-id',
                'name': '目录 A',
                'folders': <dynamic>[],
                'requests': [
                  {
                    'id': '1f727e853711c4',
                    'name': 'folderRelation/saveFolderRelationLi',
                    'collectionId': 'dup-col-id',
                    'method': 'POST',
                    'url': '/save',
                  },
                  {
                    'id': '1f727e853711c4',
                    'name': 'folderRelation/backup - 副本',
                    'collectionId': 'dup-col-id',
                    'method': 'GET',
                    'url': '/backup',
                  },
                ],
              },
              {
                'id': 'dup-folder-id',
                'name': '目录 B',
                'folders': <dynamic>[],
                'requests': <dynamic>[],
              },
            ],
            'requests': <dynamic>[],
          },
          {
            'id': 'dup-col-id',
            'name': '集合二',
            'folders': <dynamic>[],
            'requests': [
              {
                'id': 'req-in-col2',
                'name': '集合二接口',
                'collectionId': 'dup-col-id',
                'method': 'GET',
                'url': '/col2',
              },
            ],
          },
        ],
      };

      await File(p.join(mindpostDir.path, 'workspace.json')).writeAsString(
        const JsonEncoder.withIndent('  ').convert(rawWorkspace),
      );

      final storage = StorageService(customDir: tempDir);
      final ws = await storage.loadWorkspace();

      expect(ws.hasRepairedDuplicateIds, isTrue);

      // 首个节点保留原 ID，第二个冲突节点分配新 ID
      final col1 = ws.collections[0];
      final col2 = ws.collections[1];
      expect(col1.id, 'dup-col-id');
      expect(col2.id, isNot(equals('dup-col-id')));
      expect(col2.requests.single.collectionId, col2.id);

      final folderA = col1.folders[0];
      final folderB = col1.folders[1];
      expect(folderA.id, 'dup-folder-id');
      expect(folderB.id, isNot(equals('dup-folder-id')));

      final req1 = folderA.requests[0];
      final req2 = folderA.requests[1];
      expect(req1.id, '1f727e853711c4');
      expect(req2.id, isNot(equals('1f727e853711c4')));
      expect(req2.name, 'folderRelation/backup - 副本');

      // 本地 S3 配置得以保留
      expect(ws.s3Config.endpoint, 'https://s3.example.com');
      expect(ws.s3Config.bucket, 'mindpost-bucket');
      expect(ws.s3Config.accessKeyId, 'ak-local-123');
      expect(ws.s3Config.secretAccessKey, 'sk-local-456');

      // 再次从磁盘加载，确认已持久化修复结果且不再触发修复
      final reloaded = await storage.loadWorkspace();
      expect(reloaded.hasRepairedDuplicateIds, isFalse);

      final allRequestIds = reloaded.collections
          .expand((c) => c.findAllRequests())
          .map((r) => r.id)
          .toList();
      expect(allRequestIds.toSet().length, allRequestIds.length);
    });
  });

  group('ApiTreeView 复制副本与单选高亮 Widget 测试', () {
    testWidgets('复制副本后点击节点仅高亮唯一选中项', (tester) async {
      final originReq = ApiRequest(
        id: 'req-origin',
        name: 'folderRelation/saveFolderRelationLi',
        collectionId: 'col-1',
        method: HttpMethod.post,
        url: '{{baseUrl}}/save',
      );
      final col = ApiCollection(
        id: 'col-1',
        name: 'tree',
        requests: [originReq],
      );
      final workspace = Workspace(
        name: '测试空间',
        collections: [col],
      );

      String? activeRequestId = originReq.id;
      ApiRequest? lastSelected;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 600,
              child: StatefulBuilder(
                builder: (context, setState) {
                  return ApiTreeView(
                    workspace: workspace,
                    activeRequestId: activeRequestId,
                    initialExpandedIds: {'col-1'},
                    onRequestSelected: (req) {
                      setState(() {
                        activeRequestId = req.id;
                        lastSelected = req;
                      });
                    },
                    onWorkspaceChanged: () {
                      setState(() {});
                    },
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 找到原请求节点上的“更多”按钮并弹出菜单
      final moreIconFinder = find.descendant(
        of: find.ancestor(
          of: find.text('folderRelation/saveFolderRelationLi'),
          matching: find.byType(Row),
        ),
        matching: find.byIcon(Icons.more_horiz_rounded),
      );
      expect(moreIconFinder, findsOneWidget);

      await tester.tap(moreIconFinder);
      await tester.pumpAndSettle();

      // 点击“复制副本”
      await tester.tap(find.text('复制副本'));
      await tester.pumpAndSettle();

      expect(col.requests.length, 2);
      final clonedReq = col.requests[1];
      expect(clonedReq.name, 'folderRelation/saveFolderRelationLi - 副本');
      expect(clonedReq.id, isNot(equals(originReq.id)));
      expect(lastSelected?.id, clonedReq.id);
      expect(activeRequestId, clonedReq.id);

      // 校验树中仅存在 1 个选中高亮文本样式，且原节点不再处于选中态
      final palette = SidebarPalette.fromId(workspace.sidebarTheme);
      final originText = tester.widget<Text>(
        find.text('folderRelation/saveFolderRelationLi'),
      );
      final clonedText = tester.widget<Text>(
        find.text('folderRelation/saveFolderRelationLi - 副本'),
      );
      expect(originText.style?.color, palette.requestTextColor);
      expect(clonedText.style?.color, palette.activeItemTextColor);

      // 再点击原请求节点，验证只有原请求高亮、副本取消高亮
      await tester.tap(find.text('folderRelation/saveFolderRelationLi'));
      await tester.pumpAndSettle();

      expect(activeRequestId, originReq.id);
      final originTextAfterTap = tester.widget<Text>(
        find.text('folderRelation/saveFolderRelationLi'),
      );
      final clonedTextAfterTap = tester.widget<Text>(
        find.text('folderRelation/saveFolderRelationLi - 副本'),
      );
      expect(originTextAfterTap.style?.color, palette.activeItemTextColor);
      expect(clonedTextAfterTap.style?.color, palette.requestTextColor);
    });
  });
}

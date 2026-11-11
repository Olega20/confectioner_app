import 'package:flutter/material.dart';
import 'production_calendar_quantity_reconciliation.dart';

class ProductionCalendarDayRecordCard extends StatelessWidget {
  const ProductionCalendarDayRecordCard({super.key,required this.record,required this.highlighted,required this.expanded,required this.syncing,required this.remoteProducts,required this.reconciliationErrors,required this.checkingItemIds,required this.statusText,required this.statusColor,required this.onRecordTap,required this.onToggleExpanded,required this.onSync,required this.onSendReport,required this.onEdit,required this.onDelete});
  final Map<String,dynamic> record;
  final bool highlighted,expanded,syncing;
  final Map<String,List<Map<String,dynamic>>> remoteProducts;
  final Map<int,String> reconciliationErrors;
  final Set<int> checkingItemIds;
  final String statusText;
  final Color statusColor;
  final VoidCallback onRecordTap,onToggleExpanded,onSync,onSendReport,onEdit,onDelete;
  bool get _processing=>record['record_type']=='processing'||record['record_type']=='production';
  String _format(Object? q,Object? u)=>ProductionCalendarQuantityReconciliation.formatQuantity(q,u);
  String _itemStatus(Map<String,dynamic> i){if(checkingItemIds.contains(i['id']))return 'Сверяем';switch(i['sync_status']?.toString()){case 'synced':return 'Проведено в МойСклад';case 'error':return 'Ошибка отправки';case 'deleted':return 'Документ удалён в МойСклад';case 'pending_check':case 'checking':return 'Сверяем';case 'sending':return 'Отправляем';case 'pending':case 'pending_update':case 'local':return 'Ожидает отправки';case 'not_required':return 'Без документа МойСклад';default:return 'Ещё не отправлено';}}
  @override Widget build(BuildContext context){
    final colors=Theme.of(context).colorScheme;final items=(record['items'] as List? ?? const []).whereType<Map>().map((e)=>Map<String,dynamic>.from(e)).toList();
    final canSync=items.any((e)=>const{'local','pending','pending_update','pending_check','sending','checking','error'}.contains(e['sync_status']?.toString()));
    return Card(color:highlighted?colors.primaryContainer:null,child:Padding(padding:const EdgeInsets.fromLTRB(14,8,8,8),child:Column(children:[
      ListTile(contentPadding:EdgeInsets.zero,leading:CircleAvatar(child:Icon(record['record_type']=='writeoff'?Icons.remove_circle_outline:record['record_type']=='manual'?Icons.edit_note:Icons.precision_manufacturing_outlined)),title:Text(record['title']?.toString()??'Работа',style:const TextStyle(fontWeight:FontWeight.w700)),subtitle:Text('${record['employee_role']} ${record['employee_name']}\n${items.length} поз. • $statusText'),isThreeLine:true,onTap:onRecordTap),
      Align(alignment:Alignment.centerLeft,child:Wrap(spacing:8,children:[for(final item in(expanded?items:items.take(3)))_itemChip(context,item),if(items.length>3)TextButton(onPressed:onToggleExpanded,child:Text(expanded?'Свернуть':'Показать все (+${items.length-3})'))])),
      Row(children:[Expanded(child:Text(statusText,maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:statusColor,fontWeight:FontWeight.w600,fontSize:12))),if(syncing)const Padding(padding:EdgeInsets.symmetric(horizontal:8),child:SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)))else if(canSync)IconButton(visualDensity:VisualDensity.compact,constraints:const BoxConstraints.tightFor(width:36,height:36),tooltip:'Синхронизировать',onPressed:onSync,icon:const Icon(Icons.cloud_upload_outlined,size:19)),if(record['record_type']!='writeoff')TextButton.icon(style:TextButton.styleFrom(padding:const EdgeInsets.symmetric(horizontal:6),minimumSize:const Size(0,36),tapTargetSize:MaterialTapTargetSize.shrinkWrap,visualDensity:VisualDensity.compact),onPressed:onSendReport,icon:const Icon(Icons.send_outlined,size:17),label:const Text('Отчёт',style:TextStyle(fontSize:12))),IconButton(visualDensity:VisualDensity.compact,constraints:const BoxConstraints.tightFor(width:36,height:36),tooltip:'Редактировать запись и документы МойСклад',onPressed:syncing?null:onEdit,icon:const Icon(Icons.edit_outlined)),IconButton(visualDensity:VisualDensity.compact,constraints:const BoxConstraints.tightFor(width:36,height:36),tooltip:'Удалить запись и связанные документы',onPressed:syncing?null:onDelete,icon:const Icon(Icons.delete_outline))])
    ])));
  }
  Widget _itemChip(BuildContext context,Map<String,dynamic> item){
    final colors=Theme.of(context).colorScheme;final doc=item['moysklad_document_id']?.toString().trim()??'';final remote=remoteProducts[doc]??const <Map<String,dynamic>>[];final config=ProductionCalendarQuantityReconciliation.decodeConfig(item['config_json']);final multiplier=(config['piecesPerWhole'] as num?)??1;final qty=_processing?(item['quantity'] as num? ??0)*multiplier:item['quantity'];final unit=_processing?config['outputUnit']??item['quantity_unit']:item['quantity_unit'];final synced=item['sync_status']?.toString()=='synced';final mismatch=_processing&&synced&&remote.isNotEmpty&&ProductionCalendarQuantityReconciliation.productsMismatch(item,remote);final error=reconciliationErrors[item['id']];
    final label='${item['item_name']??'Работа'}: ${_processing&&synced?(remote.isNotEmpty?_format(remote.first['quantity'],((remote.first['assortment'] as Map?)?['uom'] as Map?)?['name']??item['quantity_unit']):'количество МС недоступно'):'${_format(qty,unit)} • ${_itemStatus(item)}'}';
    return ActionChip(onPressed:onRecordTap,label:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[Text(label),if(mismatch)Text('Не совпадает',style:TextStyle(color:colors.error,fontSize:11,fontWeight:FontWeight.w700)),if(_processing&&synced&&error!=null)Text('Ошибка МойСклад: $error',style:TextStyle(color:colors.error,fontSize:11,fontWeight:FontWeight.w600))else if(_processing&&synced&&remote.isEmpty)Text('В МойСклад: позиции не найдены',style:TextStyle(color:colors.error,fontSize:11,fontWeight:FontWeight.w600))]));
  }
}
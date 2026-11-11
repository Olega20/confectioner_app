import 'package:flutter/material.dart';
import 'production_calendar_quantity_reconciliation.dart';
class ProductionCalendarDeletedOperationCard extends StatelessWidget{
 const ProductionCalendarDeletedOperationCard({super.key,required this.record,required this.item});
 final Map<String,dynamic> record,item;
 @override Widget build(BuildContext context){final colors=Theme.of(context).colorScheme;return Card(child:ListTile(leading:Icon(Icons.delete_outline,color:colors.error),title:Text(item['item_name']?.toString()??item['moysklad_plan_name']?.toString()??'Техоперация',style:const TextStyle(fontWeight:FontWeight.w600)),subtitle:Text('${ProductionCalendarQuantityReconciliation.formatQuantity(item['quantity'],item['quantity_unit'])} • ${record['employee_role']??''} ${record['employee_name']??''}'),trailing:Text('Удалено в МойСклад',style:TextStyle(color:colors.error,fontWeight:FontWeight.w600))));}
}
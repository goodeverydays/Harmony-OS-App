import assert from 'node:assert/strict';
import { pbkdf2Sync, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { registerHooks, stripTypeScriptTypes } from 'node:module';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';

const utilityRoot = new URL('../entry/src/main/ets/util/', import.meta.url);
const hooks = registerHooks({
  resolve(specifier, context, next) {
    if (context.parentURL?.startsWith(utilityRoot.href)) {
      if (specifier.startsWith('@kit.')) {
        return { url: import.meta.url, shortCircuit: true };
      }
      if (specifier.startsWith('./')) {
        return next(new URL(specifier + '.ets', utilityRoot).href, context);
      }
    }
    return next(specifier, context);
  },
  load(url, context, next) {
    if (!url.startsWith(utilityRoot.href)) return next(url, context);
    const text = readFileSync(new URL(url), 'utf8');
    const source = stripTypeScriptTypes(text
      .replace(/^import \{ [^\n]+ \} from '\.\/Models';$/gm, '')
      .replace(/^import \{ common \} from '@kit.AbilityKit';$/gm, ''));
    return { format: 'module', shortCircuit: true, source };
  }
});

// Node adapters exercise the original Store and its SQL on a real SQLite
// connection. ArkData and ArkUI themselves are outside this host test.
const database = new DatabaseSync(':memory:');
const querySql = (sql, values = []) => {
  const rows = database.prepare(sql).all(...values);
  let offset = -1;
  return {
    goToNextRow: () => ++offset < rows.length,
    getRow: () => rows[offset],
    close() {}
  };
};
const executeSql = (sql, values = []) => database.prepare(sql).run(...values);
const storeAdapter = {
  querySql,
  executeSql,
  createTransaction() {
    database.exec('BEGIN');
    return {
      execute: executeSql,
      querySql,
      commit: () => database.exec('COMMIT'),
      rollback: () => database.exec('ROLLBACK')
    };
  },
  close: () => database.close()
};

export const relationalStore = { SecurityLevel: { S3: 3 }, getRdbStore: () => storeAdapter };
export const cryptoFramework = {
  createRandom: () => ({ generateRandomSync: (size) => ({ data: randomBytes(size) }) }),
  createKdf: (algorithm) => {
    assert.equal(algorithm, 'PBKDF2|SHA256');
    return {
      generateSecret: ({ algName, password, salt, iterations, keySize }) => {
        assert.equal(algName, 'PBKDF2');
        return { data: pbkdf2Sync(password, salt, iterations, keySize, 'sha256') };
      }
    };
  }
};

test('登录至结算、取消、支付、收货与评价的商城流程', async (t) => {
  const { ShopStore } = await import(new URL('Store.ets', utilityRoot));
  const { getSelectedCount, getSelectedTotal } = await import(new URL('CartCalculator.ets', utilityRoot));
  const { handleSort } = await import(new URL('ReviewSorter.ets', utilityRoot));
  const shop = new ShopStore();
  let addressId;
  let orderId;

  await t.test('注册、大小写重复校验、错误密码、登录及商品搜索', async () => {
    await shop.init({});
    await shop.init({});
    await assert.rejects(shop.register('ab', 'abc123'), /用户名/);
    await shop.register('studentA', 'abc123');
    await assert.rejects(shop.register('STUDENTA', 'abc123'), /已被注册/);
    await assert.rejects(shop.login('studentA', 'wrong123'), /用户名或密码错误/);
    await shop.login('studentA', 'abc123');
    assert.equal(shop.currentUser.username, 'studentA');
    assert.deepEqual((await shop.products('type-c', '数码')).map(p => p.id), [5]);
    assert.equal((await shop.products('zzzz')).length, 0);
  });

  await t.test('收藏、购物车、整数金额与库存约束', async () => {
    await shop.toggleFavorite(1);
    assert.equal((await shop.favorites())[0].id, 1);
    await shop.toggleFavorite(1);
    assert.deepEqual(await shop.favorites(), []);
    await Promise.all([shop.addCart(1, 2), shop.addCart(2)]);
    assert.equal(getSelectedCount(await shop.cart()), 3);
    assert.equal(getSelectedTotal(await shop.cart()), 4370);
    await shop.setQuantity(1, 3);
    assert.equal(getSelectedTotal(await shop.cart()), 6060);
    await assert.rejects(shop.setQuantity(1, 41), /超过库存/);
    await shop.setQuantity(1, 2);
    await shop.selectCart(2, false);
    assert.equal(getSelectedTotal(await shop.cart()), 3380);
  });

  await t.test('地址新增、编辑、删除和默认项，结算保留未选商品', async () => {
    const base = { id: 0, recipient: '测试收货人', phone: '13800000000', detail: '教学地址', isDefault: true };
    await assert.rejects(shop.createOrder(0), /收货地址/);
    await assert.rejects(shop.saveAddress({ ...base, phone: '123' }), /手机号/);
    await shop.saveAddress(base);
    const first = (await shop.addresses())[0];
    addressId = first.id;
    await shop.saveAddress({ ...first, detail: '教学地址 101 室' });
    await shop.saveAddress({ ...base, detail: '教学地址 202 室' });
    const second = (await shop.addresses())[0];
    assert.notEqual(second.id, addressId);
    await shop.deleteAddress(second.id);
    assert.equal((await shop.addresses())[0].isDefault, true);
    orderId = await shop.createOrder(addressId);
    assert.equal((await shop.order(orderId)).address, '教学地址 101 室');
    assert.equal((await shop.order(orderId)).total, 3380);
    assert.equal((await shop.product(1)).stock, 38);
    assert.deepEqual((await shop.cart()).map(item => [item.productId, item.selected]), [[2, false]]);
    await assert.rejects(shop.createOrder(addressId), /勾选/);
  });

  await t.test('取消补库存、付款收货、一次评价与两种排序', async () => {
    await shop.cancelOrder(orderId);
    assert.equal((await shop.order(orderId)).status, '已取消');
    assert.equal((await shop.product(1)).stock, 40);
    await assert.rejects(shop.payOrder(orderId), /状态已变化/);
    for (const rating of [5, 3]) {
      await shop.addCart(1);
      const id = await shop.createOrder(addressId);
      const [item] = await shop.orderItems(id);
      await assert.rejects(shop.addReview(item.id, rating, '验收评价'), /确认收货/);
      await shop.payOrder(id);
      assert.equal((await shop.order(id)).status, '待收货');
      await shop.receiveOrder(id);
      assert.equal((await shop.order(id)).status, '已完成');
      await shop.addReview(item.id, rating, '验收评价');
      await assert.rejects(shop.addReview(item.id, rating, '重复评价'), /已经评价/);
      assert.equal((await shop.orderItems(id))[0].reviewed, true);
    }
    const reviews = await shop.reviews(1);
    assert.deepEqual(handleSort(0, reviews).map(r => r.rating), [3, 5]);
    assert.deepEqual(handleSort(1, reviews).map(r => r.rating), [5, 3]);
  });

  await t.test('旧库重新打开保留订单快照，缺失的历史状态时间不补写', async () => {
    const completed = (await shop.orders()).find(order => order.status === '已完成');
    const history = await shop.timeline(completed.id);
    assert.deepEqual(history.map(event => event.label), ['提交订单', '模拟付款，等待收货', '确认收货']);
    assert.equal(history[0].occurredAt, completed.createdAt);
    assert.ok(history.every(event => event.occurredAt > 0 && event.occurredAt <= Date.now()));
    database.exec('DROP TABLE order_events');
    await new ShopStore().init({});
    assert.deepEqual(await shop.timeline(completed.id), [history[0]]);
    assert.equal((await shop.order(completed.id)).status, '已完成');
    const [address] = await shop.addresses();
    await shop.saveAddress({ ...address, detail: '新地址' });
    assert.equal((await shop.order(completed.id)).address, '教学地址 101 室');
  });

  await t.test('取消与付款互斥，事件写入失败回滚，库存只恢复一次', async () => {
    const stock = (await shop.product(1)).stock;
    await shop.addCart(1, 2);
    const id = await shop.createOrder(addressId);
    database.exec("CREATE TRIGGER fail_log BEFORE INSERT ON order_events BEGIN SELECT RAISE(ABORT,'fail'); END");
    await assert.rejects(shop.cancelOrder(id));
    database.exec('DROP TRIGGER fail_log');
    assert.equal((await shop.order(id)).status, '待付款');
    assert.equal((await shop.product(1)).stock, stock - 2);
    const results = await Promise.allSettled([shop.cancelOrder(id), shop.payOrder(id)]);
    assert.deepEqual(results.map(result => result.status), ['fulfilled', 'rejected']);
    await assert.rejects(shop.cancelOrder(id), /状态已变化/);
    assert.deepEqual((await shop.timeline(id)).map(event => event.label), ['提交订单', '取消订单']);
    assert.equal((await shop.product(1)).stock, stock);
  });

  await t.test('访问详情去重并按最近顺序保留六件，重开数据库后仍可读取', async () => {
    assert.deepEqual(await shop.recentProducts(), []);
    for (const id of [1, 2, 3, 4, 5, 6, 7, 4]) {
      assert.equal((await shop.viewProduct(id)).id, id);
    }
    await assert.rejects(shop.viewProduct(999), /下架/);
    const reopened = new ShopStore();
    await reopened.init({});
    await reopened.login('studentA', 'abc123');
    assert.deepEqual((await reopened.recentProducts()).map(p => p.id), [4, 7, 6, 5, 3, 2]);
  });

  await t.test('同类推荐排除本品，按价差和编号排序，不计入浏览', async () => {
    assert.deepEqual((await shop.similarProducts(2)).map(p => p.id), [3, 1]);
    assert.deepEqual((await shop.similarProducts(4)).map(p => p.id), [5, 6]);
    const { PRODUCT_CATALOG } = await import(new URL('ProductData.ets', utilityRoot));
    const saved = PRODUCT_CATALOG[0].price;
    try {
      PRODUCT_CATALOG[0].price = 1330;
      assert.deepEqual((await shop.similarProducts(2)).map(p => p.id), [1, 3]);
    } finally {
      PRODUCT_CATALOG[0].price = saved;
    }
    assert.equal((await shop.recentProducts())[0].id, 4);
  });

  await t.test('新账号看不到其他账号的订单、购物车与地址', async () => {
    shop.logout();
    await assert.rejects(shop.orders(), /先登录/);
    await shop.register('studentB', 'xyz123');
    await shop.login('studentB', 'xyz123');
    assert.deepEqual(await shop.orders(), []);
    assert.deepEqual(await shop.cart(), []);
    assert.deepEqual(await shop.addresses(), []);
    assert.deepEqual(await shop.recentProducts(), []);
    await shop.viewProduct(8);
    assert.deepEqual((await shop.recentProducts()).map(p => p.id), [8]);
    const firstUser = database.prepare('SELECT id FROM users WHERE username=?').get('studentA');
    assert.equal(database.prepare('SELECT count(*) AS n FROM recent_views WHERE user_id=?').get(firstUser.id).n, 6);
    await assert.rejects(shop.order(orderId), /订单不存在/);
    await assert.rejects(shop.timeline(orderId), /订单不存在/);
    await assert.rejects(shop.cancelOrder(orderId), /订单不存在/);
    await assert.rejects(shop.createOrder(addressId), /自己的收货地址/);
    assert.deepEqual(database.prepare('PRAGMA foreign_key_check').all(), []);
  });

  hooks.deregister();
  database.close();
});
